import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../domain/vault_preference.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'page_kit.dart';
import 'terminal_palette.dart';
import 'terminal_palette_picker.dart';
import 'terminal_shortcut_editor.dart';
import 'workspace_widgets.dart';

class TerminalFontSizePreferenceSection extends StatefulWidget {
  const TerminalFontSizePreferenceSection({super.key, required this.app});

  final AppController app;

  @override
  State<TerminalFontSizePreferenceSection> createState() =>
      _TerminalFontSizePreferenceSectionState();
}

class _TerminalFontSizePreferenceSectionState
    extends State<TerminalFontSizePreferenceSection> {
  late int _selectedFontSize;
  late int _lastPersistedFontSize;
  late String _lastVaultId;
  late int _lastVaultSelectionGeneration;
  late String _lastConflictCandidateFingerprint;
  String? _selectedConflictRecordId;
  bool _saving = false;
  bool _repairing = false;
  bool _repairOutcomeMessage = false;
  bool _saveSucceeded = false;
  String? _message;

  AppController get app => widget.app;

  List<int> get _supportedSizes =>
      VaultPreferenceRecord.supportedTerminalFontSizes.toList()..sort();

  int _validFontSize(int fontSize) =>
      VaultPreferenceRecord.supportedTerminalFontSizes.contains(fontSize)
      ? fontSize
      : VaultPreferenceRecord.defaultTerminalFontSize;

  String _candidateFingerprint() => app.terminalFontSizeConflictCandidates
      .map(
        (candidate) =>
            '${candidate.id}:${candidate.value}:${candidate.revisionId ?? ''}',
      )
      .toList(growable: false)
      .join('|');

  bool get _isDirty =>
      _selectedFontSize != _validFontSize(app.terminalFontSize);

  @override
  void initState() {
    super.initState();
    _selectedFontSize = _validFontSize(app.terminalFontSize);
    _lastPersistedFontSize = _selectedFontSize;
    _lastVaultId = app.currentVaultId;
    _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
    _lastConflictCandidateFingerprint = _candidateFingerprint();
    _selectedConflictRecordId = app.terminalFontSizeConflictRetainedRecordId;
  }

  @override
  void didUpdateWidget(covariant TerminalFontSizePreferenceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final persistedFontSize = _validFontSize(app.terminalFontSize);
    if (app.currentVaultId != _lastVaultId ||
        app.vaultSelectionGeneration != _lastVaultSelectionGeneration) {
      _selectedFontSize = persistedFontSize;
      _lastPersistedFontSize = persistedFontSize;
      _lastVaultId = app.currentVaultId;
      _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
      _lastConflictCandidateFingerprint = _candidateFingerprint();
      _selectedConflictRecordId = app.terminalFontSizeConflictRetainedRecordId;
      return;
    }

    final candidateFingerprint = _candidateFingerprint();
    if (candidateFingerprint != _lastConflictCandidateFingerprint) {
      _lastConflictCandidateFingerprint = candidateFingerprint;
      _selectedConflictRecordId = app.terminalFontSizeConflictRetainedRecordId;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }

    if (_saving) return;
    if (persistedFontSize != _lastPersistedFontSize &&
        (_selectedFontSize == _lastPersistedFontSize ||
            _selectedFontSize == persistedFontSize)) {
      _selectedFontSize = persistedFontSize;
      _lastPersistedFontSize = persistedFontSize;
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
        app.activeVault?.status != 'active' ||
        app.preferenceError != null ||
        app.hasTerminalFontSizePreferenceConflict ||
        app.terminalFontSizeConflictRepairBusy) {
      return;
    }
    final fontSize = _selectedFontSize;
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
      final outcome = await app.saveTerminalFontSizePreference(fontSize);
      if (!mounted) return;
      final sameVaultContext =
          app.currentVaultId == startingVaultId &&
          app.vaultSelectionGeneration == startingVaultGeneration;
      if (!sameVaultContext ||
          outcome != WorkspacePreferenceSaveOutcome.savedToActiveVault) {
        setState(() {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            final currentFontSize = _validFontSize(app.terminalFontSize);
            _selectedFontSize = currentFontSize;
            _lastPersistedFontSize = currentFontSize;
          }
          _message = context.l10n.vaultChangedWhileSavingTheFont(
            startingVaultName,
          );
          _saveSucceeded = false;
        });
        return;
      }
      setState(() {
        _lastPersistedFontSize = fontSize;
        _message = context.l10n.savedFontsizePxThisEncryptedPreference(
          fontSize,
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
            final currentFontSize = _validFontSize(app.terminalFontSize);
            _selectedFontSize = currentFontSize;
            _lastPersistedFontSize = currentFontSize;
          }
          _message = context.l10n.vaultChangedWhileSavingCheckThe(
            startingVaultName,
          );
          _saveSucceeded = false;
          return;
        }
        final committed = _validFontSize(app.terminalFontSize) == fontSize;
        if (committed) _lastPersistedFontSize = fontSize;
        _message = committed
            ? context.l10n.savedFontsizePxThisEncryptedPreference(fontSize)
            : context.l10n.couldNotSaveTerminalFontSize;
        _saveSucceeded = committed;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _repairConflict(String recordId) async {
    final retainedRecordId = app.terminalFontSizeConflictRetainedRecordId;
    if (_repairing ||
        app.activeVault?.canWrite != true ||
        app.activeVault?.status != 'active' ||
        !app.terminalFontSizeConflictCandidates.any(
          (candidate) => candidate.id == recordId,
        ) ||
        (retainedRecordId != null && retainedRecordId != recordId)) {
      return;
    }
    setState(() {
      _repairing = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });
    try {
      await app.repairTerminalFontSizePreferenceConflict(
        retainedRecordId: recordId,
      );
      if (!mounted) return;
      setState(() {
        _message = context.l10n.theSelectedTerminalFontSizeWas;
        _saveSucceeded = true;
        _repairOutcomeMessage = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _message = context.l10n.repairIsNotConfirmedYetSync;
        _saveSucceeded = false;
        _repairOutcomeMessage = true;
      });
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    final retainedRecordId = app.terminalFontSizeConflictRetainedRecordId;
    final conflictCandidates = app.terminalFontSizeConflictCandidates;
    final selectedCandidate = conflictCandidates
        .where((candidate) => candidate.id == _selectedConflictRecordId)
        .firstOrNull;
    final editingBlocked =
        !canWrite ||
        app.preferenceError != null ||
        app.hasTerminalFontSizePreferenceConflict ||
        app.terminalFontSizeConflictRepairBusy;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.terminalFontSize3,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (app.hasTerminalFontSizePreferenceConflict) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('terminal_font_size_conflict'),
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.chooseTheTerminalFontSizeRecord,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  context.l10n.reviewTheSizeAndRecordId,
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
                if (retainedRecordId != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    context.l10n.aPreviousRepairSelectedRetainedrecordidRetry2(
                      retainedRecordId,
                    ),
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Material(
                  type: MaterialType.transparency,
                  child: RadioGroup<String>(
                    groupValue: _selectedConflictRecordId,
                    onChanged: (recordId) {
                      if (recordId == null) return;
                      setState(() {
                        _selectedConflictRecordId = recordId;
                        _message = null;
                        _saveSucceeded = false;
                        _repairOutcomeMessage = false;
                      });
                    },
                    child: Column(
                      children: [
                        for (final candidate in conflictCandidates)
                          Builder(
                            builder: (context) {
                              final fontSize = int.tryParse(candidate.value);
                              final revisionLabel =
                                  candidate.revisionId ??
                                  context.l10n.unverified;
                              return RadioListTile<String>(
                                key: ValueKey(
                                  'terminal-font-size-conflict-${candidate.id}',
                                ),
                                contentPadding: EdgeInsets.zero,
                                value: candidate.id,
                                enabled:
                                    canWrite &&
                                    !_repairing &&
                                    !app.terminalFontSizeConflictRepairBusy &&
                                    (retainedRecordId == null ||
                                        retainedRecordId == candidate.id),
                                title: Semantics(
                                  label: context.l10n
                                      .terminalFontSizeValuevaluePxRecord(
                                        fontSize ?? candidate.value,
                                        candidate.id,
                                        revisionLabel,
                                      ),
                                  excludeSemantics: true,
                                  child: Text(
                                    fontSize == null
                                        ? context.l10n.invalidFontSizeValue
                                        : '$fontSize px',
                                  ),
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
                ),
                if (conflictCandidates.isEmpty)
                  Text(
                    context.l10n.noVerifiedCandidateIsAvailableRetry2,
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('repair_terminal_font_size_conflict'),
                  onPressed:
                      canWrite &&
                          !_repairing &&
                          !app.terminalFontSizeConflictRepairBusy &&
                          selectedCandidate != null
                      ? () => _repairConflict(selectedCandidate.id)
                      : null,
                  icon: _repairing || app.terminalFontSizeConflictRepairBusy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_circle_outline),
                  label: Text(
                    retainedRecordId == null
                        ? context.l10n.keepSelectedFontSizeAndRemove
                        : context.l10n.retryAndVerifyRepair,
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        FieldLabel(
          label: context.l10n.terminalFontSize3,
          field: (labelText) => DropdownButtonFormField<int>(
            borderRadius: dropdownRadius(context),
            key: const ValueKey('vault_terminal_font_size'),
            isExpanded: true,
            initialValue: _validFontSize(_selectedFontSize),
            decoration: InputDecoration(labelText: labelText),
            items: _supportedSizes
                .map(
                  (size) => DropdownMenuItem<int>(
                    key: ValueKey('terminal-font-size-option-$size'),
                    value: size,
                    child: Text('$size px'),
                  ),
                )
                .toList(growable: false),
            onChanged:
                !editingBlocked &&
                    !_saving &&
                    !_repairing &&
                    !app.terminalFontSizeConflictRepairBusy
                ? (fontSize) {
                    if (fontSize == null ||
                        !VaultPreferenceRecord.supportedTerminalFontSizes
                            .contains(fontSize)) {
                      return;
                    }
                    setState(() {
                      _selectedFontSize = fontSize;
                      _message = null;
                      _saveSucceeded = false;
                      _repairOutcomeMessage = false;
                    });
                  }
                : null,
          ),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const ValueKey('save_vault_terminal_font_size'),
          onPressed:
              !editingBlocked &&
                  !_saving &&
                  !_repairing &&
                  !app.terminalFontSizeConflictRepairBusy &&
                  _isDirty
              ? _save
              : null,
          icon: _saving
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cloud_sync_outlined),
          label: Text(context.l10n.saveTerminalFontSize2),
        ),
        if (app.preferenceError != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              context.l10n.vaultPreferenceDataNeedsAttentionBefore2,
              key: const ValueKey('terminal_font_size_error'),
              style: TextStyle(color: context.palette.orange, fontSize: 12),
            ),
          ),
        ] else if (!canWrite) ...[
          const SizedBox(height: 8),
          Text(
            app.activeVault == null
                ? context.l10n.openAVaultToReadOr3
                : context.l10n.thisVaultIsReadOnlyYou4,
            style: TextStyle(color: context.palette.orange, fontSize: 12),
          ),
        ],
        if (_message case final message?) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              key: const ValueKey('vault_terminal_font_size_status'),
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
    );
  }
}

class TerminalThemePreferenceSection extends StatefulWidget {
  const TerminalThemePreferenceSection({super.key, required this.app});

  final AppController app;

  @override
  State<TerminalThemePreferenceSection> createState() =>
      _TerminalThemePreferenceSectionState();
}

class _TerminalThemePreferenceSectionState
    extends State<TerminalThemePreferenceSection> {
  late VaultTerminalThemeChoice _selectedTheme;
  late VaultTerminalThemeChoice _lastPersistedTheme;
  late String _lastVaultId;
  late int _lastVaultSelectionGeneration;
  late String _lastConflictCandidateFingerprint;
  String? _selectedConflictRecordId;
  bool _saving = false;
  bool _repairing = false;
  String? _message;
  bool _saveSucceeded = false;
  bool _repairOutcomeMessage = false;

  AppController get app => widget.app;

  String _candidateFingerprint() => app.terminalThemeConflictCandidates
      .map(
        (candidate) =>
            '${candidate.id}:${candidate.value}:${candidate.revisionId ?? ''}',
      )
      .toList(growable: false)
      .join('|');

  bool get _isDirty => _selectedTheme != app.terminalTheme;

  @override
  void initState() {
    super.initState();
    _selectedTheme = app.terminalTheme;
    _lastPersistedTheme = _selectedTheme;
    _lastVaultId = app.currentVaultId;
    _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
    _lastConflictCandidateFingerprint = _candidateFingerprint();
    _selectedConflictRecordId = app.terminalThemeConflictRetainedRecordId;
  }

  @override
  void didUpdateWidget(covariant TerminalThemePreferenceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final persistedTheme = app.terminalTheme;
    if (app.currentVaultId != _lastVaultId ||
        app.vaultSelectionGeneration != _lastVaultSelectionGeneration) {
      _selectedTheme = persistedTheme;
      _lastPersistedTheme = persistedTheme;
      _lastVaultId = app.currentVaultId;
      _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
      _lastConflictCandidateFingerprint = _candidateFingerprint();
      _selectedConflictRecordId = app.terminalThemeConflictRetainedRecordId;
      return;
    }
    final candidateFingerprint = _candidateFingerprint();
    if (candidateFingerprint != _lastConflictCandidateFingerprint) {
      _lastConflictCandidateFingerprint = candidateFingerprint;
      _selectedConflictRecordId = app.terminalThemeConflictRetainedRecordId;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }
    if (_saving) return;
    if (persistedTheme != _lastPersistedTheme &&
        (_selectedTheme == _lastPersistedTheme ||
            _selectedTheme == persistedTheme)) {
      _selectedTheme = persistedTheme;
      _lastPersistedTheme = persistedTheme;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }
  }

  Future<void> _save() async {
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    if (_saving ||
        !_isDirty ||
        !canWrite ||
        app.preferenceError != null ||
        app.hasTerminalThemePreferenceConflict ||
        app.terminalThemeConflictRepairBusy) {
      return;
    }
    final theme = _selectedTheme;
    final startingVaultId = app.currentVaultId;
    final startingVaultName = app.currentVaultName;
    final startingVaultGeneration = app.vaultSelectionGeneration;
    // A saved synced theme must become visible on this device, so a device
    // palette overlay is cleared afterwards, unless the user picked a device
    // palette while the save was running.
    final palettes = TerminalPaletteController.of(context);
    final paletteGeneration = palettes.selectionGeneration;
    setState(() {
      _saving = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });
    try {
      final outcome = await app.saveTerminalThemePreference(theme);
      if (!mounted) return;
      final sameVault =
          app.currentVaultId == startingVaultId &&
          app.vaultSelectionGeneration == startingVaultGeneration;
      if (!sameVault ||
          outcome != WorkspacePreferenceSaveOutcome.savedToActiveVault) {
        setState(() {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            _selectedTheme = app.terminalTheme;
            _lastPersistedTheme = _selectedTheme;
          }
          _message = context.l10n.vaultChangedWhileSavingTheTheme(
            startingVaultName,
          );
        });
        return;
      }
      palettes.followSyncedIf(paletteGeneration);
      setState(() {
        _lastPersistedTheme = theme;
        _message = context.l10n.savedLabelThisEncryptedPreferenceWill(
          theme.label,
        );
        _saveSucceeded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        final sameVault =
            app.currentVaultId == startingVaultId &&
            app.vaultSelectionGeneration == startingVaultGeneration;
        if (!sameVault) {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            _selectedTheme = app.terminalTheme;
            _lastPersistedTheme = _selectedTheme;
          }
          _message = context.l10n.vaultChangedWhileSavingCheckThe(
            startingVaultName,
          );
          return;
        }
        final committed = app.terminalTheme == theme;
        if (committed) {
          _lastPersistedTheme = theme;
          palettes.followSyncedIf(paletteGeneration);
        }
        _message = committed
            ? context.l10n.savedLabelThisEncryptedPreferenceWill(theme.label)
            : context.l10n.couldNotSaveTerminalThemeCheck;
        _saveSucceeded = committed;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _repairConflict(String recordId) async {
    final retainedRecordId = app.terminalThemeConflictRetainedRecordId;
    if (_repairing ||
        app.activeVault?.canWrite != true ||
        app.activeVault?.status != 'active' ||
        !app.terminalThemeConflictCandidates.any(
          (candidate) => candidate.id == recordId,
        ) ||
        (retainedRecordId != null && retainedRecordId != recordId)) {
      return;
    }
    setState(() {
      _repairing = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });
    try {
      await app.repairTerminalThemePreferenceConflict(
        retainedRecordId: recordId,
      );
      if (!mounted) return;
      setState(() {
        _message = context.l10n.theSelectedTerminalThemeWasConfirmed;
        _saveSucceeded = true;
        _repairOutcomeMessage = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _message = context.l10n.repairIsNotConfirmedYetSync;
        _saveSucceeded = false;
        _repairOutcomeMessage = true;
      });
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    final retainedRecordId = app.terminalThemeConflictRetainedRecordId;
    final conflictCandidates = app.terminalThemeConflictCandidates;
    final selectedCandidate = conflictCandidates
        .where((candidate) => candidate.id == _selectedConflictRecordId)
        .firstOrNull;
    final editingBlocked =
        !canWrite ||
        app.preferenceError != null ||
        app.hasTerminalThemePreferenceConflict ||
        app.terminalThemeConflictRepairBusy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.terminalColorTheme,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (app.hasTerminalThemePreferenceConflict) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('terminal_theme_conflict'),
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.chooseTheTerminalThemeRecordTo,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  context.l10n.reviewThePaletteAndRecordId,
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
                if (retainedRecordId != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    context.l10n.aPreviousRepairSelectedRetainedrecordidRetry2(
                      retainedRecordId,
                    ),
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Material(
                  type: MaterialType.transparency,
                  child: RadioGroup<String>(
                    groupValue: _selectedConflictRecordId,
                    onChanged: (recordId) {
                      if (recordId == null) return;
                      setState(() {
                        _selectedConflictRecordId = recordId;
                        _message = null;
                        _saveSucceeded = false;
                        _repairOutcomeMessage = false;
                      });
                    },
                    child: Column(
                      children: [
                        for (final candidate in conflictCandidates)
                          RadioListTile<String>(
                            key: ValueKey(
                              'terminal-theme-conflict-${candidate.id}',
                            ),
                            contentPadding: EdgeInsets.zero,
                            value: candidate.id,
                            enabled:
                                canWrite &&
                                !_repairing &&
                                !app.terminalThemeConflictRepairBusy &&
                                (retainedRecordId == null ||
                                    retainedRecordId == candidate.id),
                            title: Semantics(
                              label: context.l10n
                                  .terminalThemeThemelabelRecordIdId(
                                    _themeLabel(candidate.value),
                                    candidate.id,
                                    candidate.revisionId ??
                                        context.l10n.unverified,
                                  ),
                              excludeSemantics: true,
                              child: Text(_themeLabel(candidate.value)),
                            ),
                            subtitle: ExcludeSemantics(
                              child: Text(
                                context.l10n.recordIdIdRevisionValuevalue(
                                  candidate.id,
                                  candidate.revisionId ??
                                      context.l10n.unverified,
                                ),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (conflictCandidates.isEmpty)
                  Text(
                    context.l10n.noVerifiedCandidateIsAvailableRetry2,
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('repair_terminal_theme_conflict'),
                  onPressed:
                      canWrite &&
                          !_repairing &&
                          !app.terminalThemeConflictRepairBusy &&
                          selectedCandidate != null
                      ? () => _repairConflict(selectedCandidate.id)
                      : null,
                  icon: _repairing || app.terminalThemeConflictRepairBusy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_circle_outline),
                  label: Text(
                    retainedRecordId == null
                        ? context.l10n.keepSelectedThemeAndRemoveDuplicates
                        : context.l10n.retryAndVerifyRepair,
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        TerminalSyncedThemeSelector(
          key: const ValueKey('vault_terminal_theme'),
          selected: _selectedTheme,
          persisted: app.terminalTheme,
          onSelected: editingBlocked || _saving || _repairing
              ? null
              : (theme) => setState(() {
                  _selectedTheme = theme;
                  _message = null;
                  _saveSucceeded = false;
                  _repairOutcomeMessage = false;
                }),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const ValueKey('save_vault_terminal_theme'),
          onPressed: !editingBlocked && !_saving && !_repairing && _isDirty
              ? _save
              : null,
          icon: _saving
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cloud_sync_outlined),
          label: Text(context.l10n.saveTerminalColorTheme),
        ),
        if (app.preferenceError != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              context.l10n.vaultPreferenceDataNeedsAttentionBefore2,
              key: const ValueKey('terminal_theme_error'),
              style: TextStyle(color: context.palette.orange, fontSize: 12),
            ),
          ),
        ] else if (!canWrite) ...[
          const SizedBox(height: 8),
          Text(
            app.activeVault == null
                ? context.l10n.openAVaultToReadOr3
                : context.l10n.thisVaultIsReadOnlyYou3,
            style: TextStyle(color: context.palette.orange, fontSize: 12),
          ),
        ],
        if (_message case final message?) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              key: const ValueKey('vault_terminal_theme_status'),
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
    );
  }

  String _themeLabel(String value) {
    try {
      return VaultTerminalThemeChoice.fromValue(value).label;
    } on FormatException {
      return context.l10n.unsupportedTheme;
    }
  }
}

class TerminalShortcutsPreferenceSection extends StatefulWidget {
  const TerminalShortcutsPreferenceSection({super.key, required this.app});

  final AppController app;

  @override
  State<TerminalShortcutsPreferenceSection> createState() =>
      _TerminalShortcutsPreferenceSectionState();
}

class _TerminalShortcutsPreferenceSectionState
    extends State<TerminalShortcutsPreferenceSection> {
  late final Map<TerminalShortcutAction, TextEditingController> _controllers;
  late String _lastVaultId;
  late int _lastVaultSelectionGeneration;
  late String _lastConflictCandidateFingerprint;
  late TerminalShortcutBindings _lastObservedBindings;
  int _draftEditGeneration = 0;
  int _observedDraftEditGeneration = 0;
  String? _selectedConflictRecordId;
  String? _message;
  bool _saving = false;
  bool _repairing = false;
  bool _saveSucceeded = false;
  bool _repairOutcomeMessage = false;

  AppController get app => widget.app;

  String _candidateFingerprint() => app.terminalShortcutsConflictCandidates
      .map(
        (candidate) =>
            '${candidate.id}:${candidate.value}:${candidate.revisionId ?? ''}',
      )
      .toList(growable: false)
      .join('|');

  TerminalShortcutBindings? get _draftBindings {
    try {
      return TerminalShortcutBindings.fromBindings({
        for (final action in TerminalShortcutAction.values)
          action: _controllers[action]!.text,
      });
    } on FormatException {
      return null;
    }
  }

  bool get _isDirty => _draftBindings != app.terminalShortcutBindings;

  @override
  void initState() {
    super.initState();
    _controllers = {
      for (final action in TerminalShortcutAction.values)
        action: TextEditingController(
          text: app.terminalShortcutBindings.chordFor(action),
        ),
    };
    _lastVaultId = app.currentVaultId;
    _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
    _lastConflictCandidateFingerprint = _candidateFingerprint();
    _lastObservedBindings = app.terminalShortcutBindings;
    _observedDraftEditGeneration = _draftEditGeneration;
    _selectedConflictRecordId = app.terminalShortcutsConflictRetainedRecordId;
  }

  @override
  void didUpdateWidget(covariant TerminalShortcutsPreferenceSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final vaultChanged =
        app.currentVaultId != _lastVaultId ||
        app.vaultSelectionGeneration != _lastVaultSelectionGeneration;
    if (vaultChanged) {
      _replaceDraft(app.terminalShortcutBindings);
      _lastObservedBindings = app.terminalShortcutBindings;
      _observedDraftEditGeneration = _draftEditGeneration;
      _lastVaultId = app.currentVaultId;
      _lastVaultSelectionGeneration = app.vaultSelectionGeneration;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
      _lastConflictCandidateFingerprint = _candidateFingerprint();
      _selectedConflictRecordId = app.terminalShortcutsConflictRetainedRecordId;
      return;
    }

    final fingerprint = _candidateFingerprint();
    if (fingerprint != _lastConflictCandidateFingerprint) {
      _lastConflictCandidateFingerprint = fingerprint;
      _selectedConflictRecordId = app.terminalShortcutsConflictRetainedRecordId;
      if (!_repairing && !_repairOutcomeMessage) {
        _message = null;
        _saveSucceeded = false;
      }
    }
    if (_saving) return;
    final currentBindings = app.terminalShortcutBindings;
    final draftBindings = _draftBindings;
    // Compare against the last value this form actually observed. Comparing
    // against currentBindings here mistakes an asynchronously received Vault
    // update for a local edit: the app already exposes the new value while
    // these text controllers still contain the old one.
    if (_draftEditGeneration != _observedDraftEditGeneration) {
      if (draftBindings == currentBindings) {
        _lastObservedBindings = currentBindings;
        _observedDraftEditGeneration = _draftEditGeneration;
      }
      return;
    }
    if (currentBindings == _lastObservedBindings) return;
    _replaceDraft(currentBindings);
    _lastObservedBindings = currentBindings;
    _observedDraftEditGeneration = _draftEditGeneration;
    if (!_repairing && !_repairOutcomeMessage) {
      _message = null;
      _saveSucceeded = false;
    }
  }

  void _replaceDraft(TerminalShortcutBindings bindings) {
    for (final action in TerminalShortcutAction.values) {
      _controllers[action]!.text = bindings.chordFor(action);
    }
  }

  void _noteDraftEdit() {
    _draftEditGeneration++;
    final currentBindings = app.terminalShortcutBindings;
    if (_draftBindings == currentBindings) {
      _lastObservedBindings = currentBindings;
      _observedDraftEditGeneration = _draftEditGeneration;
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final bindings = _draftBindings;
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    if (_saving ||
        bindings == null ||
        !_isDirty ||
        !canWrite ||
        app.preferenceError != null ||
        app.hasTerminalShortcutsPreferenceConflict ||
        app.terminalShortcutsConflictRepairBusy) {
      return;
    }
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
      final outcome = await app.saveTerminalShortcutsPreference(bindings);
      if (!mounted) return;
      final sameVault =
          app.currentVaultId == startingVaultId &&
          app.vaultSelectionGeneration == startingVaultGeneration;
      if (!sameVault ||
          outcome != WorkspacePreferenceSaveOutcome.savedToActiveVault) {
        setState(() {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            _replaceDraft(app.terminalShortcutBindings);
          }
          _message = context.l10n.vaultChangedWhileSavingTheShortcut(
            startingVaultName,
          );
        });
        return;
      }
      setState(() {
        _lastObservedBindings = bindings;
        _observedDraftEditGeneration = _draftEditGeneration;
        _message = context.l10n.terminalShortcutsSaved;
        _saveSucceeded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        final sameVault =
            app.currentVaultId == startingVaultId &&
            app.vaultSelectionGeneration == startingVaultGeneration;
        if (!sameVault) {
          if (_lastVaultId == app.currentVaultId &&
              _lastVaultSelectionGeneration == app.vaultSelectionGeneration) {
            _replaceDraft(app.terminalShortcutBindings);
          }
          _message = context.l10n.vaultChangedWhileSavingCheckThe2(
            startingVaultName,
          );
          return;
        }
        final committed = _draftBindings == app.terminalShortcutBindings;
        if (committed) {
          _lastObservedBindings = app.terminalShortcutBindings;
          _observedDraftEditGeneration = _draftEditGeneration;
        }
        _message = committed
            ? context.l10n.terminalShortcutsSaved
            : context.l10n.couldNotSaveTerminalShortcutsCheck;
        _saveSucceeded = committed;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _repairConflict(String recordId) async {
    final retainedRecordId = app.terminalShortcutsConflictRetainedRecordId;
    if (_repairing ||
        app.activeVault?.canWrite != true ||
        app.activeVault?.status != 'active' ||
        !app.terminalShortcutsConflictCandidates.any(
          (candidate) => candidate.id == recordId,
        ) ||
        (retainedRecordId != null && retainedRecordId != recordId)) {
      return;
    }
    setState(() {
      _repairing = true;
      _message = null;
      _saveSucceeded = false;
      _repairOutcomeMessage = false;
    });
    try {
      await app.repairTerminalShortcutsPreferenceConflict(
        retainedRecordId: recordId,
      );
      if (!mounted) return;
      setState(() {
        _lastObservedBindings = app.terminalShortcutBindings;
        _replaceDraft(app.terminalShortcutBindings);
        _observedDraftEditGeneration = _draftEditGeneration;
        _message = context.l10n.theSelectedShortcutBindingsWereConfirmed;
        _saveSucceeded = true;
        _repairOutcomeMessage = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _message = context.l10n.repairIsNotConfirmedYetSync;
        _saveSucceeded = false;
        _repairOutcomeMessage = true;
      });
    } finally {
      if (mounted) setState(() => _repairing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite =
        app.activeVault?.canWrite == true &&
        app.activeVault?.status == 'active';
    final retainedRecordId = app.terminalShortcutsConflictRetainedRecordId;
    final conflictCandidates = app.terminalShortcutsConflictCandidates;
    final selectedCandidate = conflictCandidates
        .where((candidate) => candidate.id == _selectedConflictRecordId)
        .firstOrNull;
    final draftBindings = _draftBindings;
    final editingBlocked =
        !canWrite ||
        app.preferenceError != null ||
        app.hasTerminalShortcutsPreferenceConflict ||
        app.terminalShortcutsConflictRepairBusy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.terminalKeyboardShortcuts,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        TerminalShortcutEditor(
          controllers: _controllers,
          fieldKey: (action) => ValueKey('terminal-shortcut-${action.name}'),
          enabled: !editingBlocked && !_saving && !_repairing,
          onChanged: () => setState(() {
            _noteDraftEdit();
            _message = null;
            _saveSucceeded = false;
            _repairOutcomeMessage = false;
          }),
        ),
        if (draftBindings == null) ...[
          const SizedBox(height: 8),
          Text(
            context.l10n.enterASupportedNonReservedChord,
            key: const ValueKey('terminal_shortcuts_validation_error'),
            style: TextStyle(color: context.palette.orange, fontSize: 12),
          ),
        ],
        if (app.hasTerminalShortcutsPreferenceConflict) ...[
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('terminal_shortcuts_conflict'),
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.chooseTheShortcutPreferenceRecordTo,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 5),
                Text(
                  context.l10n.reviewEachSynchronizedBindingAndRecord,
                  style: TextStyle(color: context.palette.muted, fontSize: 12),
                ),
                if (retainedRecordId != null) ...[
                  const SizedBox(height: 5),
                  Text(
                    context.l10n.aPreviousRepairSelectedRetainedrecordidRetry(
                      retainedRecordId,
                    ),
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Material(
                  type: MaterialType.transparency,
                  child: RadioGroup<String>(
                    groupValue: _selectedConflictRecordId,
                    onChanged: (recordId) {
                      if (recordId == null) return;
                      setState(() {
                        _selectedConflictRecordId = recordId;
                        _message = null;
                        _saveSucceeded = false;
                        _repairOutcomeMessage = false;
                      });
                    },
                    child: Column(
                      children: [
                        for (final candidate in conflictCandidates)
                          RadioListTile<String>(
                            key: ValueKey(
                              'terminal-shortcut-conflict-${candidate.id}',
                            ),
                            contentPadding: EdgeInsets.zero,
                            value: candidate.id,
                            enabled:
                                canWrite &&
                                !_repairing &&
                                !app.terminalShortcutsConflictRepairBusy &&
                                (retainedRecordId == null ||
                                    retainedRecordId == candidate.id),
                            title: Text(_formatCandidate(candidate)),
                            subtitle: Text(
                              context.l10n.recordIdIdRevisionValuevalue(
                                candidate.id,
                                candidate.revisionId ?? context.l10n.unverified,
                              ),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (conflictCandidates.isEmpty)
                  Text(
                    context.l10n.noVerifiedCandidateIsAvailableRetry,
                    style: TextStyle(
                      color: context.palette.orange,
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('repair_terminal_shortcuts_conflict'),
                  onPressed:
                      canWrite &&
                          !_repairing &&
                          !app.terminalShortcutsConflictRepairBusy &&
                          selectedCandidate != null
                      ? () => _repairConflict(selectedCandidate.id)
                      : null,
                  icon: _repairing || app.terminalShortcutsConflictRepairBusy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_circle_outline),
                  label: Text(
                    retainedRecordId == null
                        ? context.l10n.keepSelectedBindingsAndRemoveDuplicates
                        : context.l10n.retryAndVerifyRepair,
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('restore_default_terminal_shortcuts'),
              onPressed: editingBlocked || _saving || _repairing
                  ? null
                  : () => setState(() {
                      _replaceDraft(TerminalShortcutBindings.defaults);
                      _noteDraftEdit();
                      _message = null;
                      _saveSucceeded = false;
                      _repairOutcomeMessage = false;
                    }),
              icon: const Icon(Icons.restart_alt),
              label: Text(context.l10n.restoreDefaults),
            ),
            FilledButton.icon(
              key: const ValueKey('save_terminal_shortcuts'),
              onPressed:
                  !editingBlocked &&
                      !_saving &&
                      !_repairing &&
                      draftBindings != null &&
                      _isDirty
                  ? _save
                  : null,
              icon: _saving
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_sync_outlined),
              label: Text(context.l10n.saveShortcuts2),
            ),
          ],
        ),
        if (app.preferenceError != null) ...[
          const SizedBox(height: 8),
          Text(
            context.l10n.vaultPreferenceDataNeedsAttentionBefore,
            key: const ValueKey('terminal_shortcuts_error'),
            style: TextStyle(color: context.palette.orange, fontSize: 12),
          ),
        ] else if (!canWrite) ...[
          const SizedBox(height: 8),
          Text(
            app.activeVault == null
                ? context.l10n.openAVaultToReadOr2
                : context.l10n.thisVaultIsReadOnlyYou2,
            style: TextStyle(color: context.palette.orange, fontSize: 12),
          ),
        ],
        if (_message case final message?) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              key: const ValueKey('terminal_shortcuts_status'),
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
    );
  }

  String _formatCandidate(
    VaultPreferenceRecord candidate,
  ) => TerminalShortcutAction.values
      .map(
        (action) =>
            '${action.label}: ${candidate.terminalShortcutBindings.chordFor(action)}',
      )
      .join(' · ');
}
