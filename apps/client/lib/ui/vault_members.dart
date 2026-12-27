import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../cloud/cloud_access_service.dart' show CloudAccessService;
import '../credential_visibility/sensitive_clipboard.dart';
import '../crypto/vault_crypto.dart';
import '../l10n/l10n.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'cloud_access/cloud_access_common.dart';
import 'cloud_access/credential_replacement_panel.dart';
import 'cloud_access/member_directory.dart';
import 'cloud_access/vault_managers_dialog.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'home_vault_switch.dart';
import 'password_field.dart';
import 'workspace_details.dart';
import 'workspace_widgets.dart';

String vaultRoleLabel(BuildContext context, String role) => switch (role) {
  'owner' => context.l10n.cloudAccessOrgRoleOwner,
  'editor' => context.l10n.cloudAccessRoleEditor,
  'viewer' => context.l10n.cloudAccessRoleViewer,
  _ => role,
};

Future<void> exportVaultShareRequest(
  BuildContext context,
  AppController app,
) async {
  try {
    final request = app.exportVaultShareRequest();
    final controller = TextEditingController(text: request);
    await showAppDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.signedVaultShareRequest),
        content: SizedBox(
          width: appDialogWidth(context, 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.l10n.thisCardContainsTheAccountAnd),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                readOnly: true,
                minLines: 5,
                maxLines: 9,
                decoration: InputDecoration(
                  labelText: context.l10n.publicDeviceCard,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.l10n.close),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: request));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              if (context.mounted) {
                showWorkspaceNotice(
                  context,
                  context.l10n.signedShareRequestCopied,
                );
              }
            },
            icon: const Icon(Icons.copy_outlined),
            label: Text(context.l10n.copy),
          ),
        ],
      ),
    );
    controller.dispose();
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}

Future<void> inviteVaultMember(BuildContext context, AppController app) async {
  // Not disposed: the field is still drawn while the dialog closes, and the
  // next one opens over it at once.
  final cardJson = TextEditingController();
  PublicDeviceCard? recipient;
  String role = 'editor';
  String? formError;
  // credential-visibility: an admin-visible recipient needs explicit consent.
  var shareAllowed = !credentialVisibilityShareCheckRequired(app);
  final result = await showAppDialog<Map<String, dynamic>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        scrollable: true,
        title: Text(
          context.l10n.inviteToCurrentvaultname(app.currentVaultName),
        ),
        content: SizedBox(
          width: appDialogWidth(context, 580),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // credential-visibility: shared-Vault admin notice.
              CredentialVisibilitySharedVaultNotice(
                app: app,
                vaultId: app.activeVault?.id,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: cardJson,
                enabled: recipient == null,
                minLines: 5,
                maxLines: 10,
                decoration: InputDecoration(
                  labelText: context.l10n.publicDeviceCardJson,
                  errorText: formError,
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                borderRadius: dropdownRadius(context),
                isExpanded: true,
                initialValue: role,
                decoration: InputDecoration(labelText: context.l10n.vaultRole),
                items: [
                  DropdownMenuItem(
                    value: 'editor',
                    child: Text(context.l10n.editorCanEditVaultRecords),
                  ),
                  DropdownMenuItem(
                    value: 'viewer',
                    child: Text(context.l10n.viewerReadOnlyVaultAccess),
                  ),
                ],
                // The closed field has room for the role alone.
                selectedItemBuilder: (context) => [
                  for (final value in const ['editor', 'viewer'])
                    Text(vaultRoleLabel(context, value)),
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => role = value);
                },
              ),
              if (recipient != null) ...[
                const SizedBox(height: 32),
                Text(
                  context.l10n.confirmTargetName(recipient!.name),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                DetailLine(
                  label: context.l10n.thisInstance,
                  value: app.instance?.instanceId ?? '—',
                ),
                DetailLine(
                  label: context.l10n.ownerAccountId,
                  value: app.account?.accountId ?? '—',
                ),
                DetailLine(
                  label: context.l10n.accountId,
                  value: recipient!.accountId,
                ),
                DetailLine(
                  label: context.l10n.deviceId,
                  value: recipient!.deviceId,
                ),
                const SizedBox(height: 5),
                Text(
                  context.l10n.signingKeyFingerprintSha256,
                  style: TextStyle(color: context.palette.muted, fontSize: 11),
                ),
                PublicFingerprint(
                  app: app,
                  encodedKey: encodeBase64Url(recipient!.signingPublicKey),
                  color: context.palette.lime,
                ),
                const SizedBox(height: 7),
                Text(
                  context.l10n.encryptionKeyFingerprintSha256,
                  style: TextStyle(color: context.palette.muted, fontSize: 11),
                ),
                PublicFingerprint(
                  app: app,
                  encodedKey: encodeBase64Url(recipient!.encryptionPublicKey),
                  color: context.palette.teal,
                ),
                const SizedBox(height: 13),
                WorkspaceWarning(
                  text: context.l10n.thisGrantsRoleAccessToAll(
                    vaultRoleLabel(context, role),
                  ),
                ),
                // credential-visibility: recipient admin-visible warning.
                CredentialVisibilityShareRecipientGate(
                  app: app,
                  vaultId: app.activeVault?.id,
                  recipientDeviceId: recipient!.deviceId,
                  recipientName: recipient!.name,
                  onChanged: (allowed) =>
                      setDialogState(() => shareAllowed = allowed),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.l10n.cancel2),
          ),
          if (recipient == null)
            FilledButton.icon(
              onPressed: () {
                try {
                  final verified = app.verifyVaultShareRequest(cardJson.text);
                  setDialogState(() {
                    recipient = verified;
                    formError = null;
                    shareAllowed = !credentialVisibilityShareCheckRequired(app);
                  });
                } catch (error) {
                  setDialogState(() => formError = app.friendlyError(error));
                }
              },
              icon: const Icon(Icons.fingerprint),
              label: Text(context.l10n.verifyAndReview),
            )
          else ...[
            TextButton(
              onPressed: () => setDialogState(() {
                recipient = null;
                formError = null;
              }),
              child: Text(context.l10n.back),
            ),
            FilledButton.icon(
              key: const ValueKey('vault_invite_sign'),
              onPressed: !shareAllowed
                  ? null
                  : () async {
                      try {
                        final created = await app.createVaultInvitation(
                          recipient: recipient!,
                          role: role,
                        );
                        if (dialogContext.mounted) {
                          Navigator.pop(dialogContext, created);
                        }
                      } catch (error) {
                        if (dialogContext.mounted) {
                          setDialogState(
                            () => formError = app.friendlyError(error),
                          );
                        }
                      }
                    },
              icon: const Icon(Icons.key_outlined),
              label: Text(context.l10n.signAndCreateInvitation),
            ),
          ],
        ],
      ),
    ),
  );
  final token = result?['token'] as String?;
  if (token == null || !context.mounted) return;
  final expiration = result?['expires_at'] as String?;
  final vaultId = result?['vault_id'] as String? ?? app.currentVaultId;
  await showAppDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.invitationCreated),
      content: SizedBox(
        width: appDialogWidth(context, 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            WorkspaceWarning(text: context.l10n.thisIsABearerTokenShare),
            const SizedBox(height: 10),
            DetailLine(label: context.l10n.vaultId, value: vaultId),
            DetailLine(
              label: context.l10n.role,
              value: vaultRoleLabel(context, role),
            ),
            DetailLine(
              label: context.l10n.expires,
              value: cloudAccessShortTime(context, expiration),
            ),
            const SizedBox(height: 9),
            TextFormField(
              initialValue: token,
              readOnly: true,
              decoration: InputDecoration(labelText: context.l10n.oneTimeToken),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.l10n.done2),
        ),
        FilledButton.icon(
          onPressed: () async {
            SensitiveClipboard.markSecret(token);
            await Clipboard.setData(ClipboardData(text: token));
            if (dialogContext.mounted) Navigator.pop(dialogContext);
            if (context.mounted) {
              showWorkspaceNotice(context, context.l10n.invitationTokenCopied);
            }
          },
          icon: const Icon(Icons.copy_outlined),
          label: Text(context.l10n.copyToken),
        ),
      ],
    ),
  );
}

Future<void> manageVaultMembers(BuildContext context, AppController app) async {
  try {
    await app.refreshVaultMembers();
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
    return;
  }
  if (!context.mounted) return;
  await showAppDialog<void>(
    context: context,
    builder: (_) => _VaultMembersDialog(app: app),
  );
}

class _VaultMembersDialog extends StatefulWidget {
  const _VaultMembersDialog({required this.app});

  final AppController app;

  @override
  State<_VaultMembersDialog> createState() => _VaultMembersDialogState();
}

class _VaultMembersDialogState extends State<_VaultMembersDialog> {
  VaultScopeFilter _filter = VaultScopeFilter.all;
  late final _auth = app.authScopeToken;
  int _revision = 0;
  String? _busyUserId;
  String? _error;
  Timer? _presenceRefreshTimer;
  bool _presenceRefreshBusy = false;

  AppController get app => widget.app;

  bool get _membershipChangeBlocked =>
      app.syncing || app.snapshotRecoveryActive || app.vaultMembershipBusy;

  void _handleAppChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    app.addListener(_handleAppChanged);
    unawaited(_checkTakeOver());
    _presenceRefreshTimer = Timer.periodic(
      app.membersPresenceRefreshInterval,
      (_) => _refreshPresenceOnly(),
    );
  }

  @override
  void dispose() {
    app.removeListener(_handleAppChanged);
    _presenceRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshPresenceOnly() async {
    if (!mounted ||
        _presenceRefreshBusy ||
        app.vaultPresenceLoading ||
        app.vaultMembershipBusy) {
      return;
    }
    _presenceRefreshBusy = true;
    try {
      await app.refreshVaultPresenceList();
    } catch (error) {
      if (mounted) setState(() => _error = app.friendlyError(error));
    } finally {
      _presenceRefreshBusy = false;
      if (mounted) setState(() {});
    }
  }

  String _label(Map<String, dynamic> member) {
    final username = member['username'] as String?;
    if (username != null && username.trim().isNotEmpty) return username;
    final id = member['user_id'] as String? ?? 'Unknown account';
    return id.length > 13 ? '${id.substring(0, 8)}…' : id;
  }

  String? _invitationStatus(Map<String, dynamic> member) {
    if (member['state'] != 'invited') return null;
    // Was in before and only lacks the key: not an invitation gone wrong.
    if (member['waiting_for_access'] == true) return 'waiting';
    final invitation = member['invitation'];
    if (invitation is! Map) return 'reissue_required';
    final status = invitation['status'];
    return switch (status) {
      'pending' => 'pending',
      'expired' => 'expired',
      'stale' => 'stale',
      'reissue_required' => 'reissue_required',
      _ => 'reissue_required',
    };
  }

  String _memberStateLabel(Map<String, dynamic> member) {
    final state = member['state'] as String;
    if (state != 'invited') {
      return switch (state) {
        'active' => context.l10n.active2,
        'revoked' => context.l10n.revoked3,
        _ => state,
      };
    }
    return switch (_invitationStatus(member)) {
      'waiting' => context.l10n.vaultAccessPending,
      'expired' => context.l10n.invitationExpired,
      'stale' || 'reissue_required' => context.l10n.invitationNeedsReissue,
      _ => context.l10n.invitationPending,
    };
  }

  String _presenceLine(String userId) {
    if (app.vaultPresenceLoading) return context.l10n.checkingOnlineDevices;
    if (app.vaultPresenceError != null) {
      return context.l10n.onlineStatusUnavailable;
    }
    final devices = app.vaultPresenceDevices
        .where((item) => item.userId == userId)
        .toList(growable: false);
    if (devices.isEmpty) return context.l10n.noDevicesOnline;
    final latestSeen = devices
        .map((item) => item.lastSeenAt)
        .reduce((left, right) => left.isAfter(right) ? left : right);
    return context.l10n.vaultDevicesOnline(
      devices.length,
      DateFormat.Hm(currentL10n.localeName).format(latestSeen.toLocal()),
    );
  }

  Future<void> _refreshMembers() async {
    setState(() {
      _error = null;
      _revision++;
    });
    try {
      await app.refreshVaultMembers();
    } catch (error) {
      if (mounted) setState(() => _error = app.friendlyError(error));
    }
    if (mounted) setState(() {});
  }

  String? _invitationDetail(Map<String, dynamic> member) {
    switch (_invitationStatus(member)) {
      case 'pending':
        final invitation = member['invitation'];
        final rawExpiry = invitation is Map ? invitation['expires_at'] : null;
        return context.l10n.invitationExpiresFormattedexpiry(
          cloudAccessShortTime(context, rawExpiry is String ? rawExpiry : null),
        );
      case 'expired':
        return context.l10n.sendANewInvitationFromSettings;
      case 'stale':
        return context.l10n.thisInvitationWasInvalidatedAfterA;
      case 'reissue_required':
        return context.l10n.thisInvitationsValidityCouldNotBe;
      default:
        return null;
    }
  }

  Future<void> _setRole(Map<String, dynamic> member, String role) async {
    final userId = member['user_id']! as String;
    final username = _label(member);
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        icon: Icon(Icons.key_outlined, color: context.palette.lime),
        title: Text(context.l10n.rotateKeyAndChangeRole),
        content: SizedBox(
          width: appDialogWidth(context, 480),
          child: Text(
            context.l10n.changeUsernameFromItemToRole(
              username,
              vaultRoleLabel(context, '${member['role']}'),
              vaultRoleLabel(context, role),
            ),
            style: const TextStyle(height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.sync_lock_rounded),
            label: Text(
              context.l10n.changeToRole(vaultRoleLabel(context, role)),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (_membershipChangeBlocked) {
      setState(() {
        _error = context.l10n.waitForVaultSyncOrRecovery;
      });
      return;
    }
    await _runChange(
      userId,
      () => app.changeVaultMemberRole(userId: userId, role: role),
    );
  }

  Future<void> _revoke(Map<String, dynamic> member) async {
    final userId = member['user_id']! as String;
    final username = _label(member);
    final pending = member['state'] == 'invited';
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        icon: Icon(
          Icons.person_remove_alt_1_outlined,
          color: context.palette.orange,
        ),
        title: Text(
          pending
              ? context.l10n.revokeInvitation2
              : context.l10n.revokeMemberAccess,
        ),
        content: SizedBox(
          width: appDialogWidth(context, 480),
          child: Text(
            pending
                ? context.l10n.confirmCancelInvitationAndRotate(username)
                : context.l10n.confirmRemoveMemberAndRotate(username),
            style: const TextStyle(height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.keepAccess),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.orange,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.person_remove_alt_1_outlined),
            label: Text(context.l10n.revokeAndRotateKey),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (_membershipChangeBlocked) {
      setState(() {
        _error = context.l10n.waitForVaultSyncOrRecovery;
      });
      return;
    }
    await _runChange(userId, () => app.revokeVaultMember(userId));
  }

  Future<void> _transferOwnership(Map<String, dynamic> member) async {
    final userId = member['user_id']! as String;
    final username = _label(member);
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        icon: Icon(
          Icons.admin_panel_settings_outlined,
          color: context.palette.orange,
        ),
        title: Text(context.l10n.transferVaultOwnership),
        content: SizedBox(
          width: appDialogWidth(context, 480),
          child: Text(
            context.l10n.makeUsernameTheSoleOwnerYour(username),
            style: const TextStyle(height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.keepCurrentOwner),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: context.palette.orange,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.swap_horiz_rounded),
            label: Text(context.l10n.transferAndRotateKey),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (_membershipChangeBlocked) {
      setState(() {
        _error = context.l10n.waitForVaultSyncOrRecovery;
      });
      return;
    }
    final completed = await _runChange(
      userId,
      () => app.transferVaultOwnership(newOwnerUserId: userId),
    );
    // The members dialog is in this window's frame, not the root.
    if (completed && mounted) Navigator.of(context).pop();
  }

  /// Set once the server says this manager may take over from the owner.
  bool _canTakeOver = false;

  Future<void> _checkTakeOver() async {
    final vault = app.activeVault;
    if (vault == null || !app.isActingVaultManager(vault)) return;
    try {
      final overview = await app.loadVaultManagers(vault.id);
      if (mounted && app.activeVault?.id == vault.id) {
        setState(() => _canTakeOver = overview.canSucceed);
      }
    } catch (_) {
      // No button: the owner is taken to be there.
    }
  }

  Future<void> _takeOver() async {
    if (!await confirmVaultTakeOver(context, app.currentVaultName) ||
        !mounted) {
      return;
    }
    if (_membershipChangeBlocked) {
      setState(() => _error = context.l10n.waitForVaultSyncOrRecovery);
      return;
    }
    final completed = await _runChange(
      app.currentAccountId!,
      app.takeOverVault,
    );
    if (completed && mounted) Navigator.of(context).pop();
  }

  Future<void> _setManager(Map<String, dynamic> member, bool manager) async {
    final userId = member['user_id']! as String;
    await _runChange(
      userId,
      () => changeVaultManager(context, app, userId: userId, manager: manager),
    );
  }

  Future<bool> _runChange(String userId, Future<void> Function() change) async {
    var completed = false;
    setState(() {
      _busyUserId = userId;
      _error = null;
    });
    try {
      await change();
      await app.refreshVaultMembers();
      completed = true;
    } catch (error) {
      if (mounted) setState(() => _error = app.friendlyError(error));
    } finally {
      if (mounted) setState(() => _busyUserId = null);
    }
    return completed;
  }

  @override
  Widget build(BuildContext context) {
    final vault = app.activeVault;
    if (_auth != app.authScopeToken || app.workspaceLocked) {
      return const SizedBox.shrink();
    }
    final directory =
        app.api != null && CloudAccessService(app).organizationsAvailable;
    final team = app.vaultOrganization(app.currentVaultId) != null;
    final showActive =
        !directory ||
        _filter == VaultScopeFilter.all ||
        team == (_filter == VaultScopeFilter.team);
    final canManageMembers = app.canManageVaultMembers(vault);
    final owns = vault?.role == 'owner';
    final managers = vault != null && app.vaultManagersAvailable;
    final members = [...app.vaultMembers]
      ..sort((left, right) {
        final leftOwner = left['role'] == 'owner';
        final rightOwner = right['role'] == 'owner';
        if (leftOwner != rightOwner) return leftOwner ? -1 : 1;
        return _label(left)
            .toLowerCase()
            .compareTo(_label(right).toLowerCase());
      });
    final notices = [
      if (vault?.status == 'deleting' || vault?.canWrite != true)
        context.l10n.thisVaultIsReadOnlyMember,
      ?_error,
      if (app.vaultPresenceError != null)
        context.l10n.onlineDeviceStatusCouldNotBe('${app.vaultPresenceError}'),
      if (members.isEmpty) '',
    ];
    final before = [
      if (directory && showActive)
        MemberHeading(
          title: app.currentVaultName,
          team: team,
          subtitle: team ? context.l10n.teamVaultsHeading : null,
        ),
      if (showActive)
        for (final notice in notices)
          if (notice.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                context.l10n.noMembersWereReturned,
                textAlign: TextAlign.center,
              ),
            )
          else
            WorkspaceWarning(text: notice),
    ];
    final after = <Widget>[
      if (directory && _filter != VaultScopeFilter.personal)
        OrganizationMembers(key: ValueKey(('org', _revision)), app: app),
      if (directory && _filter != VaultScopeFilter.team)
        for (final other in app.vaults)
          if (other.id != app.currentVaultId &&
              other.status == 'active' &&
              app.vaultOrganization(other.id) == null)
            OtherVaultMembers(
              key: ValueKey((other.id, _revision)),
              app: app,
              vaultId: other.id,
            ),
    ];
    final count = showActive ? members.length : 0;
    if (!showActive && after.isEmpty) {
      after.add(Text(context.l10n.noVaultsFound));
    }
    return AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              directory
                  ? context.l10n.cloudAccessTabMembers
                  : context.l10n.membersCurrentvaultname(app.currentVaultName),
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: context.l10n.refreshMembersAndOnlineDevices,
            onPressed: app.vaultMembershipBusy || app.vaultPresenceLoading
                ? null
                : _refreshMembers,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      content: SizedBox(
        width: appDialogWidth(context, 580),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (directory) ...[
                VaultScopeSwitch(
                  prefix: 'members',
                  value: _filter,
                  onChanged: (filter) => setState(() => _filter = filter),
                ),
                const SizedBox(height: 12),
              ],
              Flexible(
                child: ListView.separated(
                  key: ValueKey(_filter),
                  shrinkWrap: true,
                  itemCount: before.length + count + after.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    if (index < before.length) return before[index];
                    final offset = index - before.length;
                    if (offset >= count) return after[offset - count];
                    final member = members[offset];
                    final userId = member['user_id']! as String;
                    final role = member['role']! as String;
                    final state = member['state']! as String;
                    final isOwner = role == 'owner';
                    final isActive = state == 'active';
                    final isManager =
                        managers && app.isVaultManager(vault.id, userId);
                    // A manager looks after editors and viewers who
                    // are not managers, and never themselves.
                    final actionable =
                        owns || (!isManager && userId != app.currentAccountId);
                    final invitationDetail = _invitationDetail(member);
                    final busy =
                        _busyUserId == userId || app.vaultMembershipBusy;
                    return MemberCard(
                      key: ValueKey('vault-member-$userId'),
                      name: _label(member),
                      subtitle: [
                        '${vaultRoleLabel(context, role)} · ${_memberStateLabel(member)}',
                        if (isManager) context.l10n.vaultManagerBadge,
                        ?invitationDetail,
                        if (isActive) _presenceLine(userId),
                      ].join('\n'),
                      actions: [
                        if (canManageMembers && actionable && !isOwner)
                          const SizedBox(height: 8),
                        if (canManageMembers &&
                            actionable &&
                            !isOwner &&
                            state != 'revoked')
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.end,
                            children: [
                              if (isActive)
                                OutlinedButton.icon(
                                  onPressed:
                                      busy ||
                                          _membershipChangeBlocked ||
                                          vault?.canWrite != true
                                      ? null
                                      : () => _setRole(
                                          member,
                                          role == 'editor'
                                              ? 'viewer'
                                              : 'editor',
                                        ),
                                  icon: const Icon(Icons.swap_horiz),
                                  label: Text(
                                    role == 'editor'
                                        ? context.l10n.makeViewer
                                        : context.l10n.makeEditor,
                                  ),
                                ),
                              if (owns &&
                                  managers &&
                                  isActive &&
                                  role == 'editor')
                                OutlinedButton.icon(
                                  key: ValueKey('vault-manager-toggle-$userId'),
                                  onPressed: busy || _membershipChangeBlocked
                                      ? null
                                      : () => _setManager(member, !isManager),
                                  icon: const Icon(
                                    Icons.manage_accounts_outlined,
                                  ),
                                  label: Text(
                                    isManager
                                        ? context.l10n.vaultManagerRemove
                                        : context.l10n.vaultManagerMake,
                                  ),
                                ),
                              if (owns &&
                                  isActive &&
                                  const {'editor', 'viewer'}.contains(role))
                                OutlinedButton.icon(
                                  onPressed:
                                      busy ||
                                          _membershipChangeBlocked ||
                                          vault?.canWrite != true
                                      ? null
                                      : () => _transferOwnership(member),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: context.palette.orange,
                                  ),
                                  icon: const Icon(
                                    Icons.admin_panel_settings_outlined,
                                  ),
                                  label: Text(context.l10n.transferOwnership),
                                ),
                              OutlinedButton.icon(
                                onPressed:
                                    busy ||
                                        _membershipChangeBlocked ||
                                        vault?.canWrite != true
                                    ? null
                                    : () => _revoke(member),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: context.palette.orange,
                                ),
                                icon: const Icon(
                                  Icons.person_remove_alt_1_outlined,
                                ),
                                label: Text(
                                  isActive
                                      ? context.l10n.revokeAccess
                                      : context.l10n.revokeInvitation,
                                ),
                              ),
                            ],
                          ),
                        if (canManageMembers &&
                            actionable &&
                            !isOwner &&
                            state == 'revoked')
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton(
                              key: ValueKey(
                                'vault-replace-credentials-$userId',
                              ),
                              onPressed: () => unawaited(
                                showCredentialReplacementPanel(
                                  context,
                                  app: app,
                                  userId: userId,
                                  username: _label(member),
                                  knownVaultIds: {vault!.id},
                                ),
                              ),
                              child: Text(context.l10n.credReplaceAction),
                            ),
                          ),
                        if (_busyUserId == userId) ...[
                          const SizedBox(height: 8),
                          const LinearProgressIndicator(),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (showActive && _canTakeOver && app.isActingVaultManager(vault))
          FilledButton(
            key: const ValueKey('vault-takeover'),
            onPressed: _membershipChangeBlocked ? null : _takeOver,
            child: Text(context.l10n.vaultManagerTakeOver),
          ),
        TextButton(
          onPressed: app.vaultMembershipBusy
              ? null
              : () => Navigator.pop(context),
          child: Text(context.l10n.close),
        ),
      ],
    );
  }
}

Future<void> acceptVaultInvitation(
  BuildContext context,
  AppController app,
) async {
  var token = '';
  final suppliedToken = await showAppDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text(context.l10n.acceptVaultInvitation),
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
            const SizedBox(height: 12),
            PasswordField(
              fieldKey: const ValueKey('vault_invitation_token'),
              onChanged: (value) => token = value,
              decoration: InputDecoration(
                labelText: context.l10n.invitationToken,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, token),
          child: Text(context.l10n.acceptAndUnlockVault),
        ),
      ],
    ),
  );
  if (suppliedToken == null || !context.mounted) return;
  try {
    await app.acceptVaultInvitation(suppliedToken);
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}
