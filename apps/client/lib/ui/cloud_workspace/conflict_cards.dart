import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../app_controller.dart';
import '../../domain/conflict_feed.dart';
import '../../domain/credential_conflict_merge.dart';
import '../../domain/host_security_conflict_merge.dart';
import '../../l10n/l10n.dart';
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../workspace_details.dart';
import '../workspace_widgets.dart';
import 'activity_labels.dart';
import 'workspace_name_dialog.dart';

class ConflictFeedCard extends StatefulWidget {
  const ConflictFeedCard({super.key, required this.app, required this.item});

  final AppController app;
  final ConflictFeedReviewItem item;

  @override
  State<ConflictFeedCard> createState() => _ConflictFeedCardState();
}

class _HostSecurityConflictMergeAction extends StatefulWidget {
  const _HostSecurityConflictMergeAction({
    required this.app,
    required this.conflictId,
    required this.enabled,
  });

  final AppController app;
  final String conflictId;
  final bool enabled;

  @override
  State<_HostSecurityConflictMergeAction> createState() =>
      _HostSecurityConflictMergeActionState();
}

class _HostSecurityConflictMergeActionState
    extends State<_HostSecurityConflictMergeAction> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const ValueKey('host-security-merge-open'),
    onPressed: widget.enabled && !_busy ? _open : null,
    icon: _busy
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.security_rounded, size: 16),
    label: Text(context.l10n.reviewHostConnectionSettings),
  );

  Future<void> _open() async {
    if (_busy || !widget.enabled) return;
    setState(() => _busy = true);
    try {
      final preview = await widget.app.loadHostSecurityConflictMergePreview(
        conflictId: widget.conflictId,
      );
      if (!mounted) return;
      if (preview == null) {
        showWorkspaceNotice(
          context,
          context.l10n.thisHostConflictHasNoSafely,
          error: true,
        );
        return;
      }
      final merged = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) =>
            _HostSecurityConflictMergeDialog(app: widget.app, preview: preview),
      );
      if (merged == true && mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.hostConnectionSettingsReviewedAndQueued,
        );
      }
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.unableToReviewHostConnectionSettings(
            widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class _ConflictFeedCardState extends State<ConflictFeedCard> {
  bool _actionBusy = false;
  bool _mergeEligibilityLoading = false;
  bool _credentialMergeEligible = false;
  int _mergeEligibilityGeneration = 0;

  @override
  void initState() {
    super.initState();
    _refreshCredentialMergeEligibility();
  }

  @override
  void didUpdateWidget(covariant ConflictFeedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.conflictId != widget.item.conflictId ||
        oldWidget.item.isVerified != widget.item.isVerified ||
        oldWidget.item.isResolved != widget.item.isResolved ||
        oldWidget.item.resolutionState != widget.item.resolutionState) {
      _refreshCredentialMergeEligibility();
    }
  }

  Future<void> _refreshCredentialMergeEligibility() async {
    final generation = ++_mergeEligibilityGeneration;
    final item = widget.item;
    if (!item.isVerified ||
        item.isResolved ||
        item.resolutionState == 'pending' ||
        item.resolutionState == 'committed') {
      if (mounted) {
        setState(() {
          _mergeEligibilityLoading = false;
          _credentialMergeEligible = false;
        });
      }
      return;
    }
    if (mounted) {
      setState(() {
        _mergeEligibilityLoading = true;
        _credentialMergeEligible = false;
      });
    }
    var eligible = false;
    try {
      eligible = await widget.app.isPasswordCredentialMergeEligible(
        conflictId: item.conflictId,
      );
    } catch (_) {
      // The existing branch actions remain available if preview eligibility
      // cannot be checked. The repository/controller owns the error detail.
    }
    if (!mounted || generation != _mergeEligibilityGeneration) return;
    setState(() {
      _mergeEligibilityLoading = false;
      _credentialMergeEligible = eligible;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final item = widget.item;
    final canWrite = app.activeVault?.canWrite == true;
    final waitingForPush = item.resolutionState == 'pending';
    final waitingForResolution = item.resolutionState == 'committed';
    final needsReselect = item.resolutionState == 'reselect_required';
    final terminal = item.isResolved || item.resolutionState == 'resolved';
    final canResolve =
        canWrite &&
        item.isVerified &&
        !terminal &&
        !waitingForPush &&
        !waitingForResolution &&
        !_actionBusy;
    final isHostUpdate =
        item.branchOperation == 'update' &&
        app.hosts.any((host) => host.id == item.recordId);
    final timestamp = DateTime.tryParse(item.createdAt)?.toLocal();
    final operation = switch (item.branchOperation) {
      'create' => context.l10n.newLabel,
      'update' => context.l10n.change,
      'delete' => context.l10n.delete,
      'restore' => context.l10n.restore3,
      _ => context.l10n.unknownAction,
    };
    final keyEpoch = _safeConflictCounter(item.keyEpoch);
    final membershipVersion = _safeConflictCounter(item.membershipVersion);
    final statusText = terminal
        ? context.l10n.resolved
        : waitingForPush
        ? context.l10n.waitingForThisDeviceToSync
        : waitingForResolution
        ? context.l10n.versionCommittedWaitingForTheServer
        : needsReselect
        ? context.l10n.theCurrentVersionChangedChooseAgain
        : !item.isVerified
        ? context.l10n.branchNotVerifiedYetKeptRead
        : null;

    return Card(
      key: ValueKey('conflict-feed-${item.conflictId}'),
      margin: const EdgeInsets.only(bottom: 9),
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  terminal ? Icons.task_alt_outlined : Icons.merge_type_rounded,
                  color: terminal
                      ? context.palette.teal
                      : context.palette.orange,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        app.labelForRecord(item.recordId),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        context.l10n.branchSequenceSeqValuevalue(
                          item.seq,
                          timestamp == null
                              ? item.createdAt
                              : DateFormat.yMMMd(currentL10n.localeName)
                                    .add_Hm()
                                    .format(timestamp),
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          color: context.palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                _Tag(
                  label: terminal
                      ? context.l10n.resolved
                      : context.l10n.serverBranch,
                ),
              ],
            ),
            const SizedBox(height: 10),
            DetailLine(
              label: context.l10n.branchVersion,
              value: item.branchRevisionId == null
                  ? context.l10n.unreadable
                  : shortAuditId(item.branchRevisionId),
            ),
            DetailLine(
              label: context.l10n.sourceDevice,
              value: item.branchDeviceId == null
                  ? (item.isVerified
                        ? context.l10n.unknownDevice
                        : context.l10n.notVerifiedYet)
                  : shortAuditId(item.branchDeviceId),
            ),
            DetailLine(label: context.l10n.branchActions, value: operation),
            if (keyEpoch != null)
              DetailLine(
                label: context.l10n.vaultKeyGeneration,
                value: keyEpoch,
              ),
            if (membershipVersion != null)
              DetailLine(
                label: context.l10n.membershipVersion,
                value: membershipVersion,
              ),
            DetailLine(
              label: context.l10n.currentServerVersion,
              value: !item.currentHeadExists
                  ? context.l10n.doesntExist
                  : item.currentHeadDeleted
                  ? context.l10n.deletedValuevalue(
                      item.currentHeadRevisionId == null
                          ? ''
                          : ' · ${shortAuditId(item.currentHeadRevisionId)}',
                    )
                  : '${item.currentHeadCommitted ? context.l10n.committed : context.l10n.notCommittedLocally}${item.currentHeadRevisionId == null ? '' : ' · ${shortAuditId(item.currentHeadRevisionId)}'}',
            ),
            if (item.baseRevisionId != null)
              DetailLine(
                label: context.l10n.branchsOriginalBase,
                value: shortAuditId(item.baseRevisionId),
              ),
            if (statusText != null) ...[
              const SizedBox(height: 9),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.palette.tinted(
                    item.isVerified
                        ? context.palette.teal
                        : context.palette.orange,
                    base: workspaceBlockFill(context),
                  ),
                  borderRadius: BorderRadius.circular(
                    workspaceBlockRadius(context),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      item.isVerified
                          ? Icons.info_outline_rounded
                          : Icons.gpp_bad_outlined,
                      size: 17,
                      color: item.isVerified
                          ? context.palette.teal
                          : context.palette.orange,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusText,
                        style: const TextStyle(fontSize: 12, height: 1.4),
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
                  onPressed: canResolve
                      ? () => _resolve(context, adoptBranch: true)
                      : null,
                  icon: _actionBusy
                      ? const Icon(Icons.pending_actions_rounded, size: 16)
                      : const Icon(Icons.download_done_rounded, size: 16),
                  label: Text(
                    _actionBusy
                        ? context.l10n.working
                        : context.l10n.adoptThisBranch,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: canResolve && item.currentHeadCommitted
                      ? () => _resolve(context, adoptBranch: false)
                      : null,
                  icon: const Icon(
                    Icons.check_circle_outline_rounded,
                    size: 16,
                  ),
                  label: Text(context.l10n.keepCurrentVersion),
                ),
                if (canResolve && _credentialMergeEligible)
                  OutlinedButton.icon(
                    key: const ValueKey('credential-merge-open'),
                    onPressed: () => _openCredentialMerge(context),
                    icon: const Icon(Icons.merge_rounded, size: 16),
                    label: Text(context.l10n.mergePasswordFields),
                  ),
                if (canResolve && isHostUpdate)
                  _HostSecurityConflictMergeAction(
                    app: app,
                    conflictId: item.conflictId,
                    enabled: canResolve,
                  ),
                if (canResolve && _mergeEligibilityLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (needsReselect)
                  Chip(
                    avatar: const Icon(Icons.refresh_rounded, size: 15),
                    label: Text(context.l10n.needsANewChoice),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resolve(
    BuildContext context, {
    required bool adoptBranch,
  }) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            adoptBranch
                ? context.l10n.adoptTheVerifiedDeviceBranch
                : context.l10n.keepTheCurrentCommittedVersion,
          ),
          content: Text(
            adoptBranch
                ? context.l10n.thisDeviceDecryptsTheVerifiedBranch
                : context.l10n.theCurrentServerVersionIsCommitted,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(
                adoptBranch
                    ? context.l10n.reSignAndSync
                    : context.l10n.confirmKeptVersion,
              ),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      if (adoptBranch) {
        await widget.app.adoptRemoteConflict(widget.item.conflictId);
      } else {
        await widget.app.retainCurrentConflictHead(widget.item.conflictId);
      }
      if (context.mounted) {
        final current = widget.app.feedConflictItems
            .where((item) => item.conflictId == widget.item.conflictId)
            .firstOrNull;
        final message = switch (current?.resolutionState) {
          'pending' => context.l10n.choiceSavedEncryptedOnThisDevice2,
          'committed' => context.l10n.theSelectedVersionIsCommittedWaiting,
          'reselect_required' => context.l10n.theRecordChangedAgainDuringCommit,
          'resolved' => context.l10n.conflictResolved,
          _ => context.l10n.choiceSavedTheInboxUpdatesAfter,
        };
        showWorkspaceNotice(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        final action = adoptBranch
            ? context.l10n.couldntAdoptTheBranch
            : context.l10n.couldntKeepTheCurrentVersion;
        showWorkspaceNotice(
          context,
          context.l10n.actionFriendlyerror(
            action,
            widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _openCredentialMerge(BuildContext context) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final preview = await widget.app.loadCredentialConflictMergePreview(
        conflictId: widget.item.conflictId,
      );
      if (!context.mounted) return;
      if (preview == null) {
        setState(() => _credentialMergeEligible = false);
        showWorkspaceNotice(
          context,
          context.l10n.thisConflictNoLongerSupportsPassword,
          error: true,
        );
        return;
      }
      final merged = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) =>
            _CredentialConflictMergeDialog(app: widget.app, preview: preview),
      );
      if (merged == true && context.mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.credentialMergeSavedAndSyncing,
        );
      }
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(
          context,
          context.l10n.unableToReviewPasswordFieldsFriendlyerror(
            widget.app.friendlyError(error),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }
}

class _HostSecurityConflictMergeDialog extends StatefulWidget {
  const _HostSecurityConflictMergeDialog({
    required this.app,
    required this.preview,
  });

  final AppController app;
  final HostSecurityConflictMergePreview preview;

  @override
  State<_HostSecurityConflictMergeDialog> createState() =>
      _HostSecurityConflictMergeDialogState();
}

class _HostSecurityConflictMergeDialogState
    extends State<_HostSecurityConflictMergeDialog> {
  late HostSecurityConflictMergePreview _preview = widget.preview;
  HostSecurityMergeBranch? _choice;
  bool _saving = false;
  bool _stale = false;
  bool _loadingCurrent = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      key: const ValueKey('host-security-merge-dialog'),
      semanticLabel: context.l10n.reviewHostConnectionSettings,
      title: Text(context.l10n.reviewHostConnectionSettings),
      content: SizedBox(
        width: appDialogWidth(context, 720),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 650),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.baseRevisionShortauditidCurrentHeadShortauditid2(
                    shortAuditId(_preview.baseRevisionId),
                    shortAuditId(_preview.currentHeadRevisionId),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                _buildReviewTable(theme),
                const SizedBox(height: 14),
                RadioListTile<HostSecurityMergeBranch>(
                  key: const ValueKey('host-security-merge-choice-conflict'),
                  value: HostSecurityMergeBranch.conflict,
                  groupValue: _choice,
                  onChanged: _saving || _stale
                      ? null
                      : (value) => setState(() => _choice = value),
                  title: Text(context.l10n.useTheConflictBranchTuple),
                  subtitle: Text(
                    context.l10n.branchShortauditid(
                      shortAuditId(_preview.branchRevisionId),
                    ),
                  ),
                ),
                RadioListTile<HostSecurityMergeBranch>(
                  key: const ValueKey('host-security-merge-choice-current'),
                  value: HostSecurityMergeBranch.current,
                  groupValue: _choice,
                  onChanged: _saving || _stale
                      ? null
                      : (value) => setState(() => _choice = value),
                  title: Text(context.l10n.useTheCurrentVaultTuple),
                  subtitle: Text(
                    context.l10n.headShortauditid(
                      shortAuditId(_preview.currentHeadRevisionId),
                    ),
                  ),
                ),
                if (_stale) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    key: const ValueKey('host-security-merge-stale'),
                    container: true,
                    identifier: 'host-security-merge-stale',
                    label: context.l10n.theCommittedHostChangedReviewIts,
                    child: Text(
                      context.l10n.theCommittedHostChangedAfterThis,
                      style: TextStyle(color: context.palette.orange),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    key: const ValueKey('host-security-merge-error'),
                    style: TextStyle(color: context.palette.orange),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving || _loadingCurrent
              ? null
              : () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        if (_stale)
          OutlinedButton(
            key: const ValueKey('host-security-merge-review-current'),
            onPressed: _loadingCurrent ? null : _reviewCurrent,
            child: Text(
              _loadingCurrent
                  ? context.l10n.mergeLoading
                  : context.l10n.reviewCurrentVersion,
            ),
          ),
        FilledButton(
          key: const ValueKey('host-security-merge-save'),
          onPressed: _saving || _stale || _choice == null ? null : _save,
          child: Text(
            _saving ? context.l10n.saving : context.l10n.saveReviewedTuple,
          ),
        ),
      ],
    );
  }

  Widget _buildReviewTable(ThemeData theme) {
    // Three values beside a label need room; a phone puts the label on top.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final field in _preview.fields)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Flex(
              direction: narrow ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: narrow ? null : 115,
                  child: Text(field.label, style: theme.textTheme.labelLarge),
                ),
                if (narrow)
                  _reviewValues(field)
                else
                  Expanded(child: _reviewValues(field)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _reviewValues(HostSecurityFieldPreview field) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: _reviewValue(context.l10n.mergeColumnBase, field.base)),
      const SizedBox(width: 8),
      Expanded(
        child: _reviewValue(context.l10n.mergeColumnConflict, field.conflict),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _reviewValue(context.l10n.mergeColumnCurrent, field.current),
      ),
    ],
  );

  Widget _reviewValue(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: TextStyle(fontSize: 10, color: context.palette.muted)),
      Text(value, style: const TextStyle(fontSize: 12), maxLines: 2),
    ],
  );

  Future<void> _save() async {
    final choice = _choice;
    if (choice == null || _saving || _stale) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final outcome = await widget.app.mergeHostSecurityConflict(
        conflictId: _preview.conflictId,
        expectedHeadRevisionId: _preview.currentHeadRevisionId,
        choice: choice,
      );
      if (!mounted) return;
      if (outcome.status == HostSecurityMergeStatus.reviewRequired) {
        setState(() {
          _saving = false;
          _stale = true;
          _choice = null;
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = context.l10n.couldNotSaveTheReviewedTuple(
          widget.app.friendlyError(error),
        );
      });
    }
  }

  Future<void> _reviewCurrent() async {
    if (_loadingCurrent) return;
    setState(() {
      _loadingCurrent = true;
      _error = null;
    });
    try {
      final preview = await widget.app.loadHostSecurityConflictMergePreview(
        conflictId: _preview.conflictId,
      );
      if (!mounted) return;
      if (preview == null) {
        setState(() {
          _loadingCurrent = false;
          _error = context.l10n.theHostConflictCanNoLonger;
        });
        return;
      }
      setState(() {
        _preview = preview;
        _choice = null;
        _stale = false;
        _loadingCurrent = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingCurrent = false;
        _error = context.l10n.couldNotLoadTheCurrentHost(
          widget.app.friendlyError(error),
        );
      });
    }
  }
}

class _CredentialConflictMergeDialog extends StatefulWidget {
  const _CredentialConflictMergeDialog({
    required this.app,
    required this.preview,
  });

  final AppController app;
  final CredentialConflictMergePreview preview;

  @override
  State<_CredentialConflictMergeDialog> createState() =>
      _CredentialConflictMergeDialogState();
}

class _CredentialConflictMergeDialogState
    extends State<_CredentialConflictMergeDialog> {
  late CredentialConflictMergePreview _preview = widget.preview;
  final Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
  _choices = {};
  bool _saving = false;
  bool _stale = false;
  bool _loadingCurrent = false;
  bool _revealSecret = false;
  String? _error;

  bool get _canSave =>
      !_saving &&
      !_stale &&
      _choices.containsKey(CredentialConflictMergeField.secret) &&
      (_preview.name.sameOnBothBranches ||
          _choices.containsKey(CredentialConflictMergeField.name)) &&
      (_preview.username.sameOnBothBranches ||
          _choices.containsKey(CredentialConflictMergeField.username));

  Map<CredentialConflictMergeField, CredentialConflictMergeBranch>
  get _submittedChoices => {
    for (final field in CredentialConflictMergeField.values)
      if (_choices.containsKey(field)) field: _choices[field]!,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      semanticLabel: context.l10n.mergePasswordFields,
      title: Text(context.l10n.mergePasswordFields),
      content: SizedBox(
        width: appDialogWidth(context, 620),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 620),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.currentHeadShortauditid(
                    shortAuditId(_preview.currentHeadRevisionId),
                  ),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                _buildTextField(
                  field: CredentialConflictMergeField.name,
                  label: context.l10n.name2,
                  value: _preview.name,
                ),
                const SizedBox(height: 10),
                _buildTextField(
                  field: CredentialConflictMergeField.username,
                  label: context.l10n.username,
                  value: _preview.username,
                ),
                const SizedBox(height: 10),
                _buildSecretField(),
                if (_stale) ...[
                  const SizedBox(height: 12),
                  Semantics(
                    key: const ValueKey('credential-merge-stale'),
                    container: true,
                    identifier: 'credential-merge-stale',
                    label: context.l10n.theCommittedVaultVersionChangedReview,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.palette.tinted(
                          context.palette.orange,
                          base: workspaceBlockFill(context),
                        ),
                        borderRadius: BorderRadius.circular(
                          workspaceBlockRadius(context),
                        ),
                      ),
                      child: Text(
                        context.l10n.theCurrentVaultVersionChangedWhile,
                      ),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving || _loadingCurrent
              ? null
              : () => Navigator.pop(context, false),
          child: Text(context.l10n.cancel2),
        ),
        if (_stale)
          OutlinedButton(
            key: const ValueKey('credential-merge-review-current'),
            onPressed: _loadingCurrent ? null : _reloadCurrentVersion,
            child: Text(
              _loadingCurrent
                  ? context.l10n.mergeReviewing
                  : context.l10n.reviewCurrentVersion,
            ),
          ),
        FilledButton(
          key: const ValueKey('credential-merge-save'),
          onPressed: _canSave ? _save : null,
          child: Text(
            _saving ? context.l10n.saving : context.l10n.saveMergedCredential,
          ),
        ),
      ],
    );
  }

  Widget _buildTextField({
    required CredentialConflictMergeField field,
    required String label,
    required CredentialConflictMergeFieldPreview value,
  }) {
    if (value.sameOnBothBranches) {
      return _SameCredentialField(label: label, value: value.localValue);
    }
    return _CredentialMergeChoiceGroup(
      key: ValueKey('credential-merge-field-${field.name}'),
      field: field,
      label: label,
      conflictValue: value.localValue,
      currentValue: value.remoteValue,
      selected: _choices[field],
      enabled: !_saving && !_stale,
      onChanged: (choice) => setState(() {
        _choices[field] = choice;
        _error = null;
      }),
    );
  }

  Widget _buildSecretField() {
    final value = _preview.secret;
    const obscuredValue = '••••••••';
    return _CredentialMergeChoiceGroup(
      key: const ValueKey('credential-merge-field-secret'),
      field: CredentialConflictMergeField.secret,
      label: context.l10n.passwordSecret,
      conflictValue: _revealSecret ? value.localValue : obscuredValue,
      currentValue: _revealSecret ? value.remoteValue : obscuredValue,
      selected: _choices[CredentialConflictMergeField.secret],
      enabled: !_saving && !_stale,
      trailing: IconButton(
        tooltip: _revealSecret
            ? context.l10n.hidePasswordSecret
            : context.l10n.revealPasswordSecret,
        onPressed: _saving || _stale
            ? null
            : () => setState(() => _revealSecret = !_revealSecret),
        icon: Icon(
          _revealSecret
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined,
        ),
      ),
      onChanged: (choice) => setState(() {
        _choices[CredentialConflictMergeField.secret] = choice;
        _error = null;
      }),
    );
  }

  Future<void> _reloadCurrentVersion() async {
    setState(() {
      _loadingCurrent = true;
      _error = null;
    });
    try {
      final latest = await widget.app.loadCredentialConflictMergePreview(
        conflictId: _preview.conflictId,
      );
      if (!mounted) return;
      if (latest == null) {
        setState(() {
          _error = context.l10n.passwordFieldMergeIsNoLonger;
        });
        return;
      }
      setState(() {
        _preview = latest;
        _choices.clear();
        _stale = false;
        _revealSecret = false;
      });
    } catch (error) {
      if (mounted) setState(() => _error = widget.app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _loadingCurrent = false);
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final outcome = await widget.app.mergePasswordCredentialConflict(
        conflictId: _preview.conflictId,
        expectedHeadRevisionId: _preview.currentHeadRevisionId,
        choices: _submittedChoices,
      );
      if (!mounted) return;
      if (outcome.status == CredentialConflictMergeStatus.reviewRequired) {
        setState(() {
          _choices.clear();
          _stale = true;
          _revealSecret = false;
          _error = null;
        });
        return;
      }
      Navigator.pop(context, true);
    } catch (error) {
      if (mounted) setState(() => _error = widget.app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

class _SameCredentialField extends StatelessWidget {
  const _SameCredentialField({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: label,
    child: InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: Row(
        children: [
          const Icon(Icons.check_circle_outline_rounded, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(context.l10n.sameOnBothBranchesValuevalue(value)),
          ),
        ],
      ),
    ),
  );
}

class _CredentialMergeChoiceGroup extends StatelessWidget {
  const _CredentialMergeChoiceGroup({
    super.key,
    required this.field,
    required this.label,
    required this.conflictValue,
    required this.currentValue,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    this.trailing,
  });

  final CredentialConflictMergeField field;
  final String label;
  final String conflictValue;
  final String currentValue;
  final CredentialConflictMergeBranch? selected;
  final bool enabled;
  final ValueChanged<CredentialConflictMergeBranch> onChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    identifier: 'credential-merge-field-${field.name}',
    label: label,
    child: Card(
      semanticContainer: false,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 48,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 16, end: 24),
                child: Row(
                  children: [
                    Expanded(
                      child: ExcludeSemantics(
                        child: Text(
                          label,
                          style:
                              ListTileTheme.of(context).titleTextStyle ??
                              Theme.of(context).textTheme.bodyLarge?.copyWith(
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                        ),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
            RadioListTile<CredentialConflictMergeBranch>(
              key: ValueKey('credential-merge-field-${field.name}-local'),
              value: CredentialConflictMergeBranch.local,
              groupValue: selected,
              onChanged: enabled
                  ? (branch) {
                      if (branch != null) onChanged(branch);
                    }
                  : null,
              title: Text(context.l10n.useConflictBranch),
              subtitle: Text(
                conflictValue,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              dense: true,
            ),
            RadioListTile<CredentialConflictMergeBranch>(
              key: ValueKey('credential-merge-field-${field.name}-remote'),
              value: CredentialConflictMergeBranch.remote,
              groupValue: selected,
              onChanged: enabled
                  ? (branch) {
                      if (branch != null) onChanged(branch);
                    }
                  : null,
              title: Text(context.l10n.useCurrentVaultVersion),
              subtitle: Text(
                currentValue,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              dense: true,
            ),
          ],
        ),
      ),
    ),
  );
}

String? _safeConflictCounter(String? value) =>
    value != null && RegExp(r'^(0|[1-9][0-9]{0,19})$').hasMatch(value)
    ? value
    : null;

String _conflictKindLabel(BuildContext context, String kind) => switch (kind) {
  'concurrent_edit' => context.l10n.conflictKindConcurrentEdit,
  'delete_edit' => context.l10n.conflictKindDeleteEdit,
  'id_reuse' => context.l10n.conflictKindIdReuse,
  'archive_from_other_device' => context.l10n.conflictKindOtherDevice,
  _ => context.l10n.conflictKindOther,
};

class ConflictCard extends StatelessWidget {
  const ConflictCard({super.key, required this.app, required this.conflict});
  final AppController app;
  final Map<String, dynamic> conflict;

  @override
  Widget build(BuildContext context) {
    final id = conflict['record_id'] as String? ?? 'unknown';
    final conflictId = conflict['conflict_id'] as String? ?? '';
    final kind = conflict['kind'] as String? ?? 'concurrent_edit';
    if (kind == 'record_redacted') {
      final proof = conflict['redaction_proof'] is Map
          ? Map<String, dynamic>.from(conflict['redaction_proof'] as Map)
          : const <String, dynamic>{};
      return Card(
        key: ValueKey('redacted-draft-$conflictId'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.delete_forever_outlined,
                    color: context.palette.orange,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          app.labelForRecord(id),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        _Tag(label: context.l10n.redactedDraft),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                context.l10n.theServerProvidedASignedCleanup,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              if (proof['redaction_id'] is String) ...[
                const SizedBox(height: 8),
                Text(
                  context.l10n.redactionProofItem('${proof['redaction_id']}'),
                  style: TextStyle(
                    fontSize: 11,
                    color: context.palette.muted,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    final local = Map<String, dynamic>.from(conflict['branch_envelope'] as Map);
    final remote = Map<String, dynamic>.from(
      conflict['remote_envelope'] as Map,
    );
    final localHeader = Map<String, dynamic>.from(local['header'] as Map);
    final remoteHeader = remote['header'] is Map
        ? Map<String, dynamic>.from(remote['header'] as Map)
        : null;
    final canWrite = app.activeVault?.canWrite == true;
    final feedConflict = app.feedConflictItemForLocalConflict(conflictId, id);
    final verifiedFeedConflict = feedConflict != null && feedConflict.isVerified
        ? feedConflict
        : null;
    final canReviewHostSecurityConflict =
        canWrite &&
        verifiedFeedConflict?.branchOperation == 'update' &&
        verifiedFeedConflict != null &&
        !verifiedFeedConflict.isTerminal &&
        !const {
          'pending',
          'committed',
        }.contains(verifiedFeedConflict.resolutionState) &&
        app.hosts.any((host) => host.id == id);
    final canResolveLocalConflict =
        canWrite &&
        !const {'pending', 'committed'}.contains(feedConflict?.resolutionState);
    final canAdoptFeedBranch =
        canResolveLocalConflict &&
        feedConflict != null &&
        feedConflict.isVerified &&
        !feedConflict.isTerminal &&
        (!feedConflict.currentHeadExists || feedConflict.currentHeadCommitted);
    final canRetainFeedHead =
        canResolveLocalConflict &&
        feedConflict != null &&
        feedConflict.isVerified &&
        !feedConflict.isTerminal &&
        feedConflict.currentHeadCommitted &&
        !const {'pending', 'committed'}.contains(feedConflict.resolutionState);
    final importedFromOtherDevice = kind == 'archive_from_other_device';
    final isWorkspaceConflict = app.savedWorkspaces.any(
      (workspace) => workspace.id == id,
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: context.palette.orange,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      Text(
                        app.labelForRecord(id),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      _Tag(label: _conflictKindLabel(context, kind)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.localRevisionItem('${localHeader['revision_id']}'),
              style: TextStyle(
                fontSize: 11,
                color: context.palette.muted,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 3),
            Text(
              remoteHeader == null
                  ? context.l10n.remoteHeadIsAbsent
                  : context.l10n.remoteRevisionItem(
                      '${remoteHeader['revision_id']}',
                    ),
              style: TextStyle(
                fontSize: 11,
                color: context.palette.muted,
                fontFamily: 'monospace',
              ),
            ),
            if (verifiedFeedConflict != null) ...[
              const SizedBox(height: 9),
              DetailLine(
                label: context.l10n.branchActions,
                value: switch (verifiedFeedConflict.branchOperation) {
                  'create' => context.l10n.newLabel,
                  'update' => context.l10n.change,
                  'delete' => context.l10n.delete,
                  'restore' => context.l10n.restore3,
                  _ => context.l10n.unknownAction,
                },
              ),
              DetailLine(
                label: context.l10n.currentServerVersion,
                value: !verifiedFeedConflict.currentHeadExists
                    ? context.l10n.doesntExist
                    : verifiedFeedConflict.currentHeadDeleted
                    ? context.l10n.deleted
                    : verifiedFeedConflict.currentHeadCommitted
                    ? context.l10n.committed
                    : context.l10n.notCommittedLocally,
              ),
            ] else if (feedConflict != null) ...[
              const SizedBox(height: 9),
              Text(
                context.l10n.theCrossDeviceBranchIsntVerified,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
            if (isWorkspaceConflict ||
                importedFromOtherDevice ||
                remoteHeader == null) ...[
              const SizedBox(height: 12),
              Text(
                isWorkspaceConflict
                    ? context.l10n.concurrentLayoutEditsAreKeptAs
                    : importedFromOtherDevice
                    ? context.l10n.thisSignedOutboxBranchCameFrom
                    : context.l10n.theLocalBranchAndItsOriginal,
                style: TextStyle(
                  color: context.palette.muted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (isWorkspaceConflict)
                  OutlinedButton.icon(
                    key: ValueKey('workspace-conflict-copy-$conflictId'),
                    // Copying this branch creates a different record, so it
                    // remains available while a feed resolution is pending.
                    // The repository still rechecks that the source branch
                    // is open before staging the copy.
                    onPressed: canWrite
                        ? () => _copyWorkspaceBranch(context, conflictId)
                        : null,
                    icon: const Icon(Icons.copy_all_outlined, size: 16),
                    label: Text(context.l10n.saveLocalLayoutAsNamedCopy),
                  ),
                OutlinedButton.icon(
                  onPressed: canResolveLocalConflict
                      ? () => _resolve(context, conflictId, true)
                      : null,
                  icon: const Icon(Icons.computer_rounded, size: 16),
                  label: Text(context.l10n.keepThisDeviceVersion),
                ),
                if (remoteHeader != null)
                  FilledButton.icon(
                    onPressed: canResolveLocalConflict
                        ? () => _resolve(context, conflictId, false)
                        : null,
                    icon: const Icon(Icons.cloud_download_outlined, size: 16),
                    label: Text(context.l10n.useSyncedVersion),
                  ),
                if (canReviewHostSecurityConflict)
                  _HostSecurityConflictMergeAction(
                    app: app,
                    conflictId: conflictId,
                    enabled: canReviewHostSecurityConflict,
                  ),
                if (feedConflict != null &&
                    feedConflict.isVerified &&
                    !feedConflict.isTerminal)
                  OutlinedButton.icon(
                    key: ValueKey('adopt-feed-conflict-$conflictId'),
                    onPressed: canAdoptFeedBranch
                        ? () => _adoptFeedConflictBranch(context, conflictId)
                        : null,
                    icon: const Icon(Icons.call_received_rounded, size: 16),
                    label: Text(context.l10n.adoptThisBranch),
                  ),
                if (feedConflict != null)
                  OutlinedButton.icon(
                    key: ValueKey('retain-current-feed-conflict-$conflictId'),
                    onPressed: canRetainFeedHead
                        ? () => _retainCurrentFeedHead(context, conflictId)
                        : null,
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: Text(context.l10n.keepCurrentVersion),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resolve(BuildContext context, String id, bool keepLocal) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          keepLocal
              ? context.l10n.keepThisDeviceVersion2
              : context.l10n.useTheSyncedVersion,
        ),
        content: Text(context.l10n.aNewEncryptedRevisionWillBe),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.createResolution),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.resolveConflict(id, keepLocal: keepLocal);
      if (context.mounted) {
        final stillOpen = app.openConflicts.any(
          (item) =>
              item['conflict_id'] == id &&
              item['record_id'] == conflict['record_id'],
        );
        showWorkspaceNotice(
          context,
          stillOpen
              ? context.l10n.resolutionSavedOnThisDeviceWaiting
              : context.l10n.conflictResolutionSynced,
        );
      }
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _retainCurrentFeedHead(
    BuildContext context,
    String conflictId,
  ) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.keepTheCurrentCommittedVersion),
        content: Text(context.l10n.theServerMarksTheCurrentCommitted),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.confirmKeptVersion),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.retainCurrentConflictHead(conflictId);
      if (context.mounted) {
        final current = app.feedConflictItemForLocalConflict(
          conflictId,
          conflict['record_id'] as String,
        );
        final message = switch (current?.resolutionState) {
          'resolved' => context.l10n.conflictResolved,
          'committed' => context.l10n.theCurrentVersionIsCommittedWaiting,
          'pending' => context.l10n.choiceSavedEncryptedOnThisDevice,
          'reselect_required' => context.l10n.theRecordChangedCheckTheCurrent,
          _ => context.l10n.choiceSavedOnThisDeviceWaiting,
        };
        showWorkspaceNotice(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _adoptFeedConflictBranch(
    BuildContext context,
    String conflictId,
  ) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.adoptTheVerifiedDeviceBranch),
        content: Text(context.l10n.theBranchAndTheCurrentRecord),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.reSignAndSync),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await app.adoptRemoteConflict(conflictId);
      if (context.mounted) {
        final current = app.feedConflictItemForLocalConflict(
          conflictId,
          conflict['record_id'] as String,
        );
        final message = switch (current?.resolutionState) {
          'resolved' => context.l10n.conflictResolved,
          'committed' => context.l10n.theSelectedBranchIsCommittedWaiting,
          'pending' => context.l10n.branchSavedEncryptedOnThisDevice,
          'reselect_required' => context.l10n.theRecordChangedCheckTheCurrent,
          _ => context.l10n.branchSavedOnThisDeviceWaiting,
        };
        showWorkspaceNotice(context, message);
      }
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _copyWorkspaceBranch(
    BuildContext context,
    String conflictId,
  ) async {
    final name = await workspaceNamePrompt(
      context,
      title: context.l10n.saveConflictBranchAsWorkspaceCopy,
      initialValue:
          '${app.labelForRecord(conflict['record_id'] as String)} copy',
    );
    if (name == null || !context.mounted) return;
    try {
      await app.saveWorkspaceConflictBranchAsNamedCopy(
        conflictId: conflictId,
        copyName: name,
      );
      if (context.mounted) {
        showWorkspaceNotice(context, context.l10n.theLocalLayoutBranchWasSaved);
      }
    } catch (error) {
      if (context.mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(
      color: context.palette.fill,
      borderRadius: BorderRadius.circular(AppDensity.of(context).radiusSm),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 9, color: context.palette.muted),
    ),
  );
}
