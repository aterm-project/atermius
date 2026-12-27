import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../domain/vault_managers.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'password_field.dart';
import 'vault_members.dart' show vaultRoleLabel;
import 'workspace_details.dart';
import 'workspace_widgets.dart';

/// A Vault this account belongs to and has no key for yet.
class PendingVaultRow extends StatelessWidget {
  const PendingVaultRow(this.pending, {super.key});
  final PendingVaultAccess pending;

  @override
  Widget build(BuildContext context) => ListTile(
    key: ValueKey('vault-access-pending-${pending.vaultId}'),
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.hourglass_empty_rounded),
    title: Text(pending.label),
    subtitle: Text(context.l10n.vaultAccessPending),
  );
}

class VaultLifecycleTile extends StatelessWidget {
  const VaultLifecycleTile({
    required this.vault,
    required this.displayName,
    required this.isCurrent,
    required this.busy,
    this.onOpen,
    this.onDelete,
    this.onCancel,
    super.key,
  });

  final VaultDescriptor vault;
  final String displayName;
  final bool isCurrent;
  final bool busy;
  final Future<void> Function()? onOpen;
  final Future<void> Function()? onDelete;
  final Future<void> Function()? onCancel;

  @override
  Widget build(BuildContext context) {
    final deleting = vault.status == 'deleting';
    final statusLabel = switch (vault.status) {
      'active' => vault.canWrite ? context.l10n.active : context.l10n.readOnly2,
      'deleting' => context.l10n.deletionScheduled,
      _ => context.l10n.vaultStatusUnavailable,
    };
    final statusColor = switch (vault.status) {
      'active' when vault.canWrite => context.palette.teal,
      'deleting' => context.palette.orange,
      _ => context.palette.muted,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      decoration: BoxDecoration(
        color: workspaceBlockFill(context),
        borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Status and actions go below the name: beside it a phone leaves it
          // a few letters per line.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 10),
                  child: Icon(
                    Icons.folder_outlined,
                    color: context.palette.lime,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(displayName),
                      const SizedBox(height: 2),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          Text(
                            vaultRoleLabel(context, vault.role),
                            style: TextStyle(
                              color: context.palette.muted,
                              fontSize: 11,
                            ),
                          ),
                          _StatusDot(label: statusLabel, color: statusColor),
                          if (isCurrent && onOpen == null && !deleting)
                            _StatusDot(
                              label: context.l10n.currentVault,
                              color: context.palette.lime,
                            ),
                          if (vault.adminVisible) // credential-visibility
                            const CredentialVisibilityVaultBadge(),
                        ],
                      ),
                    ],
                  ),
                ),
                if (onOpen != null)
                  IconButton(
                    tooltip: context.l10n.openVault,
                    onPressed: () => unawaited(onOpen!()),
                    icon: const Icon(Icons.open_in_new_rounded),
                  ),
              ],
            ),
          ),
          if (deleting) ...[
            const SizedBox(height: 14),
            Text(
              context.l10n.readOnlyGracePeriodAllMembers,
              style: TextStyle(color: statusColor, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 7),
            DetailLine(
              label: context.l10n.deletionRequested,
              value: _vaultLifecycleDate(vault.requestedAt),
              mono: false,
            ),
            DetailLine(
              label: context.l10n.permanentPurgeAfter,
              value: _vaultLifecycleDate(vault.purgeAfter),
              mono: false,
            ),
            const SizedBox(height: 7),
            Text(
              context.l10n.atTheServerDeadlineRecordsHistory,
              style: TextStyle(
                color: context.palette.muted,
                fontSize: 11,
                height: 1.5,
              ),
            ),
            if (vault.role == 'owner' &&
                vault.canCancel &&
                onCancel != null) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  onPressed: busy ? null : () => unawaited(onCancel!()),
                  icon: const Icon(Icons.undo_rounded),
                  label: Text(context.l10n.cancelDeletion),
                ),
              ),
            ],
          ] else if (vault.status == 'active' && vault.role == 'owner') ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: busy || onDelete == null
                    ? null
                    : () => unawaited(onDelete!()),
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(context.l10n.scheduleVaultDeletion),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class VaultReadOnlyBanner extends StatelessWidget {
  const VaultReadOnlyBanner({super.key, required this.vault});

  final VaultDescriptor vault;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
    color: context.palette.orange.withValues(alpha: .1),
    child: Row(
      children: [
        Icon(
          Icons.lock_clock_outlined,
          color: context.palette.orange,
          size: 18,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            context.l10n.vaultDeletionIsScheduledThisVault(
              _vaultLifecycleDate(vault.purgeAfter),
            ),
            style: const TextStyle(fontSize: 11, height: 1.4),
          ),
        ),
      ],
    ),
  );
}

String _vaultLifecycleDate(String? value) {
  if (value == null) return '—';
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return value;
  return DateFormat.yMMMd(currentL10n.localeName)
      .add_jm()
      .format(parsed.toLocal());
}

Future<void> refreshVaultStates(BuildContext context, AppController app) async {
  try {
    await app.refreshVaultLifecycle();
    if (context.mounted) {
      showWorkspaceNotice(
        context,
        context.l10n.vaultStatesRefreshedFromTheServer,
      );
    }
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

Future<void> deleteVault(
  BuildContext context,
  AppController app,
  VaultDescriptor vault,
) async {
  final vaultName = app.vaultNameFor(vault.id);
  final confirmImpact = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.scheduleVaultDeletion2),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.l10n.vaultVaultname(vaultName)),
            const SizedBox(height: 11),
            Text(
              context.l10n.theServerWillStartItsConfigured,
              style: const TextStyle(height: 1.5),
            ),
            const SizedBox(height: 10),
            Text(
              context.l10n.atTheDeadlineTheServerPurges,
              style: TextStyle(color: context.palette.muted, height: 1.5),
            ),
            if (app.pendingCount > 0) ...[
              const SizedBox(height: 10),
              WorkspaceWarning(
                text: context.l10n.pendingcountEncryptedLocalChangeSAre(
                  app.pendingCount,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.keepVault),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(dialogContext, true),
          icon: const Icon(Icons.arrow_forward_rounded),
          label: Text(context.l10n.continueToReAuthenticate),
        ),
      ],
    ),
  );
  if (confirmImpact != true || !context.mounted) return;

  final password = TextEditingController();
  final nameConfirmation = TextEditingController();
  var submitting = false;
  String? errorMessage;
  final scheduled = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.confirmAndReAuthenticate),
        content: SizedBox(
          width: appDialogWidth(context, 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.currentAccountValuevalue(
                  app.authenticatedUsername ?? '—',
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: nameConfirmation,
                autofocus: true,
                onChanged: (_) => setDialogState(() {}),
                decoration: InputDecoration(
                  labelText: context.l10n.typeVaultnameToConfirm(vaultName),
                ),
              ),
              const SizedBox(height: 18),
              PasswordField(
                fieldKey: const ValueKey('vault_deletion_password'),
                controller: password,
                onChanged: (_) => setDialogState(() {}),
                decoration: InputDecoration(
                  labelText: context.l10n.reEnterAccountMasterPassword,
                  helperText: context.l10n.thePasswordStaysInThisForm,
                ),
              ),
              if (errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  errorMessage!,
                  style: TextStyle(color: context.palette.red, height: 1.4),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: submitting
                ? null
                : () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton.icon(
            onPressed:
                submitting ||
                    app.vaultLifecycleBusy ||
                    nameConfirmation.text.trim() != vaultName ||
                    password.text.isEmpty
                ? null
                : () async {
                    setDialogState(() {
                      submitting = true;
                      errorMessage = null;
                    });
                    try {
                      await app.scheduleVaultDeletion(
                        vaultId: vault.id,
                        username: app.authenticatedUsername ?? '',
                        password: password.text,
                      );
                      if (dialogContext.mounted) {
                        Navigator.pop(dialogContext, true);
                      }
                    } catch (error) {
                      setDialogState(() {
                        submitting = false;
                        errorMessage = app.friendlyError(error);
                      });
                    }
                  },
            icon: submitting
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.delete_forever_outlined),
            label: Text(
              submitting
                  ? context.l10n.vaultDeletionScheduling
                  : context.l10n.scheduleDeletion,
            ),
          ),
        ],
      ),
    ),
  );
  password.clear();
  password.dispose();
  nameConfirmation.dispose();
  if (scheduled == true && context.mounted) {
    final current = app.vaults.where((item) => item.id == vault.id).firstOrNull;
    showWorkspaceNotice(
      context,
      current?.purgeAfter == null
          ? context.l10n.deletionScheduledByTheServer
          : context.l10n.deletionScheduledServerPurgeAfterVaultlifecycledate(
              _vaultLifecycleDate(current!.purgeAfter),
            ),
    );
  }
}

Future<void> cancelVaultDeletion(
  BuildContext context,
  AppController app,
  VaultDescriptor vault,
) async {
  final vaultName = app.vaultNameFor(vault.id);
  final continueCancel = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.cancelScheduledDeletion),
      content: Text(
        context.l10n.cancelThePendingDeletionForVaultname(
          vaultName,
          _vaultLifecycleDate(vault.purgeAfter),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.keepScheduledDeletion),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(context.l10n.continueLabel),
        ),
      ],
    ),
  );
  if (continueCancel != true || !context.mounted) return;

  final password = TextEditingController();
  var submitting = false;
  String? errorMessage;
  final canceled = await showAppDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(context.l10n.reAuthenticateToCancel),
        content: SizedBox(
          width: appDialogWidth(context, 450),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.currentAccountValuevalue(
                  app.authenticatedUsername ?? '—',
                ),
              ),
              const SizedBox(height: 18),
              PasswordField(
                fieldKey: const ValueKey('account_deletion_cancel_password'),
                controller: password,
                autofocus: true,
                onChanged: (_) => setDialogState(() {}),
                decoration: InputDecoration(
                  labelText: context.l10n.reEnterAccountMasterPassword,
                ),
              ),
              if (errorMessage != null) ...[
                const SizedBox(height: 10),
                Text(
                  errorMessage!,
                  style: TextStyle(color: context.palette.red, height: 1.4),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: submitting
                ? null
                : () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton.icon(
            onPressed:
                submitting || app.vaultLifecycleBusy || password.text.isEmpty
                ? null
                : () async {
                    setDialogState(() {
                      submitting = true;
                      errorMessage = null;
                    });
                    try {
                      await app.cancelVaultDeletion(
                        vaultId: vault.id,
                        username: app.authenticatedUsername ?? '',
                        password: password.text,
                      );
                      if (dialogContext.mounted) {
                        Navigator.pop(dialogContext, true);
                      }
                    } catch (error) {
                      setDialogState(() {
                        submitting = false;
                        errorMessage = app.friendlyError(error);
                      });
                    }
                  },
            icon: submitting
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.undo_rounded),
            label: Text(
              submitting
                  ? context.l10n.vaultDeletionCanceling
                  : context.l10n.cancelDeletion,
            ),
          ),
        ],
      ),
    ),
  );
  password.clear();
  password.dispose();
  if (canceled == true && context.mounted) {
    showWorkspaceNotice(
      context,
      context.l10n.deletionCanceledPendingEncryptedSyncCan,
    );
  }
}

Future<void> createVault(BuildContext context, AppController app) async {
  var name = '';
  final value = await showAppDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.createVault),
      content: SizedBox(
        width: appDialogWidth(context, 420),
        child: TextField(
          autofocus: true,
          onChanged: (value) => name = value,
          onSubmitted: (value) => Navigator.pop(context, value),
          decoration: InputDecoration(labelText: context.l10n.vaultName),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, name),
          child: Text(context.l10n.createEncryptedVault),
        ),
      ],
    ),
  );
  if (value == null) return;
  try {
    await app.createVault(value);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.label, required this.color});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 6,
        height: 6,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          label,
          style: TextStyle(
            fontSize: 9,
            letterSpacing: .6,
            color: color,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );
}
