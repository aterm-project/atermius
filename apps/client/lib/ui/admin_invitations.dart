import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../credential_visibility/credential_visibility_models.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_account_names.dart';
import 'admin_facts.dart';
import 'admin_reauth.dart';
import 'admin_table.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'credential_visibility/credential_visibility_admin_ui.dart';
import 'credential_visibility/credential_visibility_widgets.dart';
import 'page_kit.dart';

class _AdminAccountInvitationForm extends StatefulWidget {
  const _AdminAccountInvitationForm({
    required this.app,
    required this.onCreated,
  });

  final AppController app;
  final VoidCallback onCreated;

  @override
  State<_AdminAccountInvitationForm> createState() =>
      _AdminAccountInvitationFormState();
}

class _AdminAccountInvitationFormState
    extends State<_AdminAccountInvitationForm> {
  late final _names = AccountNamesDraft(withEmail: app.accountEmailAvailable);
  var _expiresInDays = 7;
  CredentialVisibilityMode? _credentialVisibility; // credential-visibility
  var _submitting = false;
  String? _error;

  AppController get app => widget.app;

  Future<void> _submit() async {
    if (_submitting) return;
    final l10n = context.l10n;
    final names = _names.read(l10n);
    if (names == null) {
      setState(() => _error = null);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final success = await app.issueAdminAccountInvitation(
      username: names.username,
      email: names.email,
      expiresInDays: _expiresInDays,
      credentialVisibility: _credentialVisibility,
    );
    if (!mounted) {
      // Nobody is left to show the token to.
      if (success) app.clearAdminAccountInvitationToken();
      return;
    }
    if (success) {
      widget.onCreated();
      return;
    }
    // Said here, beside its field where it has one, and not again behind the
    // sheet.
    final error = app.adminAccountInvitationActionError;
    app.adminAccountInvitationActionError = null;
    final placed = _names.refuse(
      l10n,
      app.adminAccountInvitationActionErrorCode,
    );
    setState(() {
      _submitting = false;
      _error = placed ? null : error;
    });
  }

  @override
  void dispose() {
    _names.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AccountNamesFields(
        draft: _names,
        enabled: !_submitting,
        onSubmitted: _submit,
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<int>(
        borderRadius: dropdownRadius(context),
        key: const ValueKey('admin_account_invitation_expiry'),
        initialValue: _expiresInDays,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: context.l10n.invitationExpiresInDays,
        ),
        items: [
          for (var day = 1; day <= 30; day++)
            DropdownMenuItem(
              value: day,
              child: Text(context.l10n.adminDaysCount(day)),
            ),
        ],
        onChanged: _submitting
            ? null
            : (value) {
                if (value != null) setState(() => _expiresInDays = value);
              },
      ),
      // Credential visibility stays with root administrators.
      if (app.isInstanceAdmin)
        CredentialVisibilityInvitationField(
          app: app,
          value: _credentialVisibility,
          onChanged: _submitting
              ? null
              : (value) => setState(() => _credentialVisibility = value),
        ),
      if (_error case final error?)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(error, style: TextStyle(color: context.palette.red)),
        ),
      const SizedBox(height: 16),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FilledButton(
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.l10n.createInvitation),
        ),
      ),
    ],
  );
}

class _AdminAccountInvitationTokenDialog extends StatefulWidget {
  const _AdminAccountInvitationTokenDialog({
    required this.app,
    required this.tokenBuffer,
    required this.username,
    required this.email,
    required this.expiresAt,
  });

  final AppController app;
  final _TransientInvitationToken tokenBuffer;
  final String username;
  final String? email;
  final DateTime? expiresAt;

  @override
  State<_AdminAccountInvitationTokenDialog> createState() =>
      _AdminAccountInvitationTokenDialogState();
}

class _AdminAccountInvitationTokenDialogState
    extends State<_AdminAccountInvitationTokenDialog> {
  var _copied = false;
  String? _copyError;

  Future<void> _copyToken() async {
    if (_copied) return;
    final token = widget.tokenBuffer.value;
    if (token == null || token.isEmpty) return;
    try {
      SensitiveClipboard.markSecret(token);
      await Clipboard.setData(ClipboardData(text: token));
      if (!mounted) return;
      widget.tokenBuffer.clear();
      widget.app.clearAdminAccountInvitationToken();
      setState(() {
        _copied = true;
        _copyError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _copyError = widget.app.friendlyError(error));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.accountInvitationCreated),
    content: SizedBox(
      width: appDialogWidth(context, 520),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.l10n.copyThisOneTimeInvitationToken),
            const SizedBox(height: 12),
            if (widget.username != widget.email)
              AdminLine(label: context.l10n.username, value: widget.username),
            if (widget.email case final email?)
              AdminLine(label: context.l10n.accountEmailLabel, value: email),
            AdminLine(
              label: context.l10n.expires,
              value: widget.expiresAt == null
                  ? '—'
                  : adminDate(context, widget.expiresAt!, time: true),
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.oneTimeInvitationToken,
              key: const ValueKey('admin_account_invitation_token'),
              style: TextStyle(
                color: context.palette.text,
                fontSize: 12,
                fontFamily: 'monospace',
                letterSpacing: 0.2,
              ),
            ),
            const SizedBox(height: 6),
            DecoratedBox(
              decoration: BoxDecoration(
                color: context.palette.fill,
                borderRadius: BorderRadius.circular(
                  AppDensity.of(context).radiusMd,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: widget.tokenBuffer.value == null
                    ? const SizedBox.shrink()
                    : SelectionContainer.disabled(
                        child: Text(
                          widget.tokenBuffer.value!,
                          key: const ValueKey(
                            'admin_account_invitation_token_value',
                          ),
                          style: TextStyle(
                            color: context.palette.text,
                            fontSize: 12,
                            fontFamily: 'monospace',
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
              ),
            ),
            if (_copied)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(context.l10n.invitationTokenCopied),
              ),
            if (_copyError case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error,
                  style: TextStyle(color: context.palette.red),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.done2),
      ),
      FilledButton.icon(
        onPressed: _copied ? null : _copyToken,
        icon: const Icon(Icons.copy_outlined),
        label: Text(context.l10n.copyInvitationToken),
      ),
    ],
  );
}

class _TransientInvitationToken {
  _TransientInvitationToken(this.value);

  String? value;

  void clear() => value = null;
}

/// Issues an account invitation and shows its one-time token.
Future<void> issueAdminInvitation(
  BuildContext context,
  AppController app,
) async {
  var created = false;
  await showAdminSideSheet(
    context: context,
    app: app,
    title: context.l10n.issueAccountInvitation,
    allowed: () =>
        app.page == WorkspacePage.admin &&
        app.canInstance(InstanceCapability.accountsWrite),
    builder: (sheet) => _AdminAccountInvitationForm(
      app: app,
      onCreated: () {
        created = true;
        Navigator.pop(sheet);
      },
    ),
  );
  if (!created || !context.mounted) return;
  var token = app.adminAccountInvitationToken;
  if (token == null || token.isEmpty) return;
  final tokenBuffer = _TransientInvitationToken(token);
  token = null;
  final issuedUsername = app.adminAccountInvitationTokenUsername ?? '';
  final issuedEmail = app.adminAccountInvitationTokenEmail;
  final expiresAt = app.adminAccountInvitationTokenExpiresAt;
  try {
    await showAppDialog<void>(
      context: context,
      builder: (_) => _AdminAccountInvitationTokenDialog(
        app: app,
        tokenBuffer: tokenBuffer,
        username: issuedUsername,
        email: issuedEmail,
        expiresAt: expiresAt,
      ),
    );
  } finally {
    tokenBuffer.clear();
    app.clearAdminAccountInvitationToken();
  }
}

class AdminAccountInvitationsCard extends StatefulWidget {
  const AdminAccountInvitationsCard({super.key, required this.app});

  final AppController app;

  @override
  State<AdminAccountInvitationsCard> createState() =>
      _AdminAccountInvitationsCardState();
}

class _AdminAccountInvitationsCardState
    extends State<AdminAccountInvitationsCard> {
  AppController get app => widget.app;

  Future<void> _loadInvitations() async {
    await Future.wait([
      app.loadAdminAccountInvitations(offset: 0),
      app.loadAdminAccounts(offset: app.adminAccountsPage?.offset ?? 0),
    ]);
  }

  Future<void> _confirmRevoke(AdminAccountInvitationMetadata invitation) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.revokeAccountInvitation),
        content: Text(
          context.l10n.thePendingInvitationForUsernameWill(invitation.username),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.cancel2),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.confirmRevokeInvitation),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await app.revokeAdminAccountInvitation(
      invitationId: invitation.invitationId,
    );
  }

  Future<void> _open(AdminAccountInvitationMetadata opened) => showAdminDetails(
    context: context,
    app: app,
    title: context.l10n.adminInvitationDetails,
    allowed: () =>
        app.page == WorkspacePage.admin &&
        app.canInstance(InstanceCapability.accountsRead),
    builder: (context) {
      final invitation =
          app.adminAccountInvitationsPage?.invitations
              .where((item) => item.invitationId == opened.invitationId)
              .firstOrNull ??
          opened;
      final busy = app.adminAccountInvitationBusyId == invitation.invitationId;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            invitation.username,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          _adminInvitationStatus(context, invitation.status),
          const SizedBox(height: 8),
          if (adminSecondaryEmail(invitation.username, invitation.email)
              case final email?)
            AdminField(context.l10n.accountEmailLabel, email),
          if (invitation.issuedBy case final issuer?)
            AdminField(context.l10n.adminIssuedBy, issuer),
          AdminField(
            context.l10n.created,
            adminDate(context, invitation.createdAt, time: true),
          ),
          AdminField(
            context.l10n.expires,
            adminDate(context, invitation.expiresAt, time: true),
          ),
          // credential-visibility: the invitation's explicit mode.
          if (CredentialVisibilityMode.tryParse(invitation.credentialVisibility)
              case final mode?)
            AdminField(
              context.l10n.cvSectionTitle,
              credentialVisibilityModeLabel(context.l10n, mode),
            ),
          if (app.adminAccountInvitationActionError case final error?)
            Text(
              context.l10n.invitationActionFailedError(error),
              style: TextStyle(color: context.palette.red),
            ),
          if (invitation.status == 'pending' &&
              app.canInstance(InstanceCapability.accountsWrite)) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: busy
                  ? null
                  : () => unawaited(_confirmRevoke(invitation)),
              icon: busy
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.link_off_rounded),
              label: Text(context.l10n.revokeInvitation),
            ),
          ],
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final page = app.adminAccountInvitationsPage;
    final first = page == null || page.invitations.isEmpty
        ? 0
        : page.offset + 1;
    final last = page == null ? 0 : page.offset + page.invitations.length;
    final canRevoke = app.canInstance(InstanceCapability.accountsWrite);
    return AdminCard(
      key: const ValueKey('admin_account_invitations_card'),
      title: l10n.accountInvitations,
      primary: !app.canInstance(InstanceCapability.accountsWrite)
          ? null
          : TextButton.icon(
              key: const ValueKey('admin_account_invitation_issue'),
              onPressed:
                  app.adminAccountInvitationSubmitting ||
                      app.adminAccountInvitationBusyId != null
                  ? null
                  : () => unawaited(issueAdminInvitation(context, app)),
              icon: const Icon(Icons.person_add_alt_1_rounded),
              label: Text(l10n.issueAccountInvitation),
            ),
      actions: [
        AdminRefreshButton(
          key: const ValueKey('admin_account_invitations_load'),
          tooltip: page == null
              ? l10n.loadAccountInvitations
              : l10n.refreshAccountInvitations,
          busy: app.adminAccountInvitationsLoading,
          onPressed: () => unawaited(_loadInvitations()),
        ),
      ],
      children: [
        if (app.adminAccountInvitationsError case final error?) ...[
          const SizedBox(height: 12),
          Semantics(
            label: l10n.couldntLoadTheAccountInvitationList,
            child: Text(
              l10n.couldntLoadTheInvitationListError(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: app.adminAccountInvitationsLoading
                ? null
                : () => unawaited(_loadInvitations()),
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text(l10n.retryAccountInvitations),
          ),
        ],
        if (app.adminAccountInvitationActionError case final error?) ...[
          const SizedBox(height: 12),
          Semantics(
            label: l10n.adminAccountInvitationActionFailed,
            child: Text(
              l10n.invitationActionFailedError(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
        ],
        if (app.adminAccountInvitationNotice case final notice?) ...[
          const SizedBox(height: 12),
          Text(notice, style: TextStyle(color: context.palette.lime)),
        ],
        if (app.adminAccountInvitationsLoading && page == null) ...[
          const SizedBox(height: 14),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(l10n.loadingAccountInvitations),
        ] else if (page case final value?) ...[
          const SizedBox(height: 8),
          Text(
            value.total == 0
                ? l10n.noAccountInvitationsFound
                : value.invitations.isEmpty
                ? l10n.noInvitationsOnThisPage
                : l10n.showingFirstLastOfAdmincountInvitations(
                    first,
                    last,
                    adminCount(value.total),
                  ),
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
          if (value.invitations.isNotEmpty) ...[
            const SizedBox(height: 12),
            AdminTable(
              compactBelow: 700,
              columns: [
                AdminColumn(l10n.adminUsersColumnUser, flex: 3),
                AdminColumn(l10n.adminIssuedBy, flex: 2),
                AdminColumn(l10n.adminValidFor, width: 90),
                AdminColumn(l10n.adminUsersColumnStatus, width: 120),
                AdminColumn(l10n.expires, width: 132),
              ],
              rows: [
                for (final invitation in value.invitations)
                  AdminRow(
                    key: ValueKey(
                      'admin_account_invitation_${invitation.invitationId}',
                    ),
                    onTap: () => unawaited(_open(invitation)),
                    action: !canRevoke || invitation.status != 'pending'
                        ? null
                        : IconButton(
                            key: ValueKey(
                              'admin_account_invitation_revoke_'
                              '${invitation.invitationId}',
                            ),
                            tooltip: l10n.revokeInvitation,
                            onPressed: app.adminAccountInvitationBusyId != null
                                ? null
                                : () => unawaited(_confirmRevoke(invitation)),
                            icon: const Icon(Icons.link_off_rounded),
                          ),
                    cells: [
                      adminNamesCell(
                        context,
                        adminCellTitle(invitation.username),
                        adminSecondaryEmail(
                          invitation.username,
                          invitation.email,
                        ),
                      ),
                      adminCell(context, invitation.issuedBy ?? '—'),
                      adminCell(context, _validFor(l10n, invitation)),
                      _adminInvitationStatus(context, invitation.status),
                      adminCell(
                        context,
                        adminDate(context, invitation.expiresAt),
                        muted: true,
                      ),
                    ],
                    compact: [
                      adminNamesCell(
                        context,
                        adminCellTitle(invitation.username),
                        adminSecondaryEmail(
                          invitation.username,
                          invitation.email,
                        ),
                      ),
                      const SizedBox(height: 5),
                      _adminInvitationStatus(context, invitation.status),
                      const SizedBox(height: 5),
                      adminCell(
                        context,
                        [
                          ?invitation.issuedBy,
                          _validFor(l10n, invitation),
                        ].join(' · '),
                        muted: true,
                      ),
                      adminCell(
                        context,
                        '${l10n.expires} '
                        '${adminDate(context, invitation.expiresAt)}',
                        muted: true,
                      ),
                    ],
                  ),
              ],
            ),
          ],
          AdminPager(
            previousLabel: l10n.previousInvitations,
            nextLabel: l10n.nextInvitations,
            hasPrevious: value.hasPrevious,
            hasNext: value.hasNext,
            onPrevious: app.adminAccountInvitationsLoading
                ? null
                : () => unawaited(app.previousAdminAccountInvitationsPage()),
            onNext: app.adminAccountInvitationsLoading
                ? null
                : () => unawaited(app.nextAdminAccountInvitationsPage()),
          ),
        ],
      ],
    );
  }
}

/// How long an invitation was issued for.
String _validFor(
  AppLocalizations l10n,
  AdminAccountInvitationMetadata invitation,
) {
  final span = invitation.expiresAt.difference(invitation.createdAt);
  if (span.inHours >= 24) {
    return l10n.adminDaysCount((span.inHours / 24).round());
  }
  return span.inHours >= 1
      ? l10n.hostUseHours(span.inHours)
      : l10n.sessionReconnectMinutes(span.inMinutes);
}

Widget _adminInvitationStatus(BuildContext context, String status) =>
    StatusChip(
      label: switch (status) {
        'pending' => context.l10n.pending,
        'expired' => context.l10n.expired,
        'consumed' => context.l10n.consumed,
        'revoked' => context.l10n.revoked3,
        _ => status,
      },
      tone: switch (status) {
        'pending' => context.palette.teal,
        'expired' || 'revoked' => context.palette.orange,
        _ => context.palette.muted,
      },
    );
