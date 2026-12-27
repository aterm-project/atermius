import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_panel.dart';
import 'admin_table.dart';
import 'app_theme.dart';
import 'page_kit.dart';
import 'settings_scaffold.dart';

AdminPanelSection adminAuditSection() => AdminPanelSection(
  id: 'audit',
  icon: Icons.fact_check_outlined,
  title: (l10n) => l10n.auditLog,
  wide: true,
  available: (app) => app.canInstance(InstanceCapability.auditRead),
  onFirstShown: (app) {
    if (app.adminAuditPage == null && !app.adminAuditLoading) {
      unawaited(app.refreshInstanceAdminAudit());
    }
  },
  builder: (_, app) =>
      SettingsCards(children: [_InstanceAdminAuditCard(app: app)]),
);

String _instanceAdminAuditActionLabel(String action) => switch (action) {
  'instance.online_settings_updated' => currentL10n.onlinePolicyAudit,
  'instance.online_invitation_revoked' => currentL10n.onlineRevokeAudit,
  'admin.metrics_credential_rotated' =>
    currentL10n.anAdministratorRotatedThePrometheusScrape,
  'admin.metrics_credential_revoked' =>
    currentL10n.anAdministratorRevokedThePrometheusScrape,
  'admin.account_disabled' => currentL10n.anAdministratorDisabledTheAccount,
  'admin.account_enabled' => currentL10n.anAdministratorEnabledTheAccount,
  'admin.account_names_changed' => currentL10n.auditAccountNamesChanged,
  'admin.account_session_revoked' =>
    currentL10n.anAdministratorRevokedAnAccountSession,
  'admin.password_reset_issued' => currentL10n.resetCodeIssued,
  'admin.account_sessions_revoked' =>
    currentL10n.anAdministratorRevokedAllOfThe,
  'admin.backup_completed' => currentL10n.adminBackupCompleted,
  'admin.backup_failed' => currentL10n.adminBackupFailed,
  'admin.backup_interrupted' => currentL10n.adminBackupInterrupted,
  'admin.backup_requested' => currentL10n.anAdministratorRequestedABackup,
  'admin.backup_schedule_updated' =>
    currentL10n.anAdministratorChangedTheScheduledBackup,
  'admin.backup_started' => currentL10n.adminBackupStarted,
  'admin.maintenance_completed' => currentL10n.adminMaintenanceJobCompleted,
  'admin.maintenance_failed' => currentL10n.adminMaintenanceJobFailed,
  'admin.maintenance_interrupted' => currentL10n.adminMaintenanceJobInterrupted,
  'admin.maintenance_requested' =>
    currentL10n.anAdministratorRequestedAMaintenanceJob,
  'admin.maintenance_started' => currentL10n.adminMaintenanceJobStarted,
  'admin.sync_policy_updated' =>
    currentL10n.anAdministratorChangedTheRecordHistoryLimit,
  // The relay policy and relay groups are gone, but the audit log keeps the
  // events recorded while they existed.
  'admin.relay_policy_updated' => currentL10n.anAdministratorUpdatedTheSshRelay,
  'admin.relay_group_created' => currentL10n.anAdministratorCreatedAnSshRelay,
  'admin.relay_group_renamed' => currentL10n.anAdministratorRenamedAnSshRelay,
  'admin.relay_group_deleted' => currentL10n.anAdministratorDeletedAnSshRelay,
  'admin.relay_group_membership_updated' =>
    currentL10n.anAdministratorChangedSshRelayAccess,
  'admin.relay_group_policy_updated' =>
    currentL10n.anAdministratorChangedTheSshRelay,
  'admin.relay_group_policy_reset' =>
    currentL10n.anAdministratorResetTheSshRelay,
  'admin.restore_completed' => currentL10n.adminRestoreJobCompleted,
  'admin.restore_failed' => currentL10n.adminRestoreJobFailed,
  'admin.restore_interrupted' => currentL10n.adminRestoreJobInterrupted,
  'admin.restore_requested' => currentL10n.anAdministratorRequestedARestoreJob,
  'admin.restore_stage_discarded' =>
    currentL10n.anAdministratorDiscardedTheIsolatedRestore,
  'admin.restore_started' => currentL10n.adminRestoreJobStarted,
  'admin.vault_quota_set' => currentL10n.anAdministratorChangedTheVaultQuota,
  'instance.account_invitation_issued' =>
    currentL10n.instanceAdminInvitationIssued,
  'instance.account_invitation_revoked' =>
    currentL10n.instanceAdminInvitationRevoked,
  'instance.role_set' => currentL10n.auditInstanceRoleSet,
  'instance.role_removed' => currentL10n.auditInstanceRoleRemoved,
  'instance.organization_owner_set' => currentL10n.auditOrganizationOwnerSet,
  'instance.organization_invitation_created' =>
    currentL10n.auditOrganizationInvitationCreated,
  'instance.organization_member_role_changed' =>
    currentL10n.orgRoleChangedAudit,
  'instance.organization_membership_added' =>
    currentL10n.auditOrganizationMembershipAdded,
  'instance.organization_member_removed' =>
    currentL10n.auditOrganizationMemberRemoved,
  'instance.credential_escrow_key_created' => currentL10n.auditEscrowKeyCreated,
  'instance.credential_escrow_key_reset' => currentL10n.auditEscrowKeyReset,
  'instance.credential_escrow_key_wrap_stored' =>
    currentL10n.auditEscrowKeyWrapStored,
  'instance.credential_escrow_listed' => currentL10n.auditEscrowListed,
  'instance.credential_escrow_viewed' => currentL10n.auditEscrowViewed,
  'instance.credential_policy_changed' =>
    currentL10n.auditCredentialPolicyChanged,
  'instance.credential_visibility_changed' =>
    currentL10n.auditCredentialVisibilityChanged,
  'admin.security_policy_updated' => currentL10n.auditSecurityPolicyUpdated,
  'admin.security_network_unblocked' =>
    currentL10n.auditSecurityNetworkUnblocked,
  // Keep older rows written before action names were namespaced readable.
  'maintenance.backup.completed' => currentL10n.backupCompleted,
  _ => action.replaceAll('.', ' · '),
};

String _instanceAdminAuditResultLabel(String result) => switch (result) {
  'success' => currentL10n.succeeded,
  'failure' => currentL10n.failed,
  _ => currentL10n.unknownResult,
};

class _InstanceAdminAuditCard extends StatelessWidget {
  const _InstanceAdminAuditCard({required this.app});

  final AppController app;

  Future<void> _open(BuildContext context, InstanceAdminAuditEvent event) =>
      showAdminDetails(
        context: context,
        app: app,
        title: context.l10n.adminEventDetails,
        allowed: () =>
            app.page == WorkspacePage.admin &&
            app.canInstance(InstanceCapability.auditRead),
        builder: (context) => _InstanceAdminAuditEventDetails(event: event),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final page = app.adminAuditPage;
    Widget result(InstanceAdminAuditEvent event) => StatusChip(
      label: _instanceAdminAuditResultLabel(event.result),
      tone: event.result == 'success'
          ? context.palette.lime
          : context.palette.red,
    );
    return AdminCard(
      title: l10n.instanceAdminAudit,
      actions: [
        AdminRefreshButton(
          tooltip: page == null ? l10n.loadAdminAudit : l10n.refreshAdminAudit,
          busy: app.adminAuditLoading,
          onPressed: () => unawaited(app.refreshInstanceAdminAudit()),
        ),
      ],
      children: [
        if (app.adminAuditError case final error?) ...[
          const SizedBox(height: 12),
          Semantics(
            label: l10n.couldntLoadInstanceAdminAuditRecords,
            child: Text(
              l10n.couldntLoadInstanceAdminAuditRecords2(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: app.adminAuditLoading
                ? null
                : () => unawaited(app.refreshInstanceAdminAudit()),
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text(l10n.reloadFirstPage),
          ),
        ] else if (app.adminAuditLoading && page == null) ...[
          const SizedBox(height: 14),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(l10n.readingInstanceAdminAuditRecords),
        ] else if (page case final value?) ...[
          if (value.events.isEmpty) ...[
            const SizedBox(height: 8),
            Text(
              l10n.noInstanceAdminAuditEvents,
              style: TextStyle(color: context.palette.muted, fontSize: 12),
            ),
          ] else ...[
            const SizedBox(height: 12),
            AdminTable(
              columns: [
                AdminColumn(l10n.adminColumnAction),
                AdminColumn(l10n.result, width: 110),
                AdminColumn(l10n.adminColumnTime, width: 160),
              ],
              rows: [
                for (final event in value.events)
                  AdminRow(
                    key: ValueKey('admin_audit_${event.eventId}'),
                    onTap: () => unawaited(_open(context, event)),
                    cells: [
                      adminCellTitle(
                        _instanceAdminAuditActionLabel(event.action),
                      ),
                      result(event),
                      adminCell(
                        context,
                        adminDate(context, event.occurredAt, time: true),
                        muted: true,
                      ),
                    ],
                    compact: [
                      Text(
                        _instanceAdminAuditActionLabel(event.action),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 5),
                      result(event),
                      const SizedBox(height: 5),
                      adminCell(
                        context,
                        adminDate(context, event.occurredAt, time: true),
                        muted: true,
                      ),
                    ],
                  ),
              ],
            ),
          ],
          AdminPager(
            label: l10n.pageValuevalue(app.adminAuditPageIndex + 1),
            hasPrevious: app.adminAuditPageIndex > 0,
            hasNext: value.hasMore,
            onPrevious: app.adminAuditLoading
                ? null
                : () => unawaited(app.previousInstanceAdminAuditPage()),
            onNext: app.adminAuditLoading
                ? null
                : () => unawaited(app.nextInstanceAdminAuditPage()),
          ),
        ],
      ],
    );
  }
}

class _InstanceAdminAuditEventDetails extends StatelessWidget {
  const _InstanceAdminAuditEventDetails({required this.event});

  final InstanceAdminAuditEvent event;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _instanceAdminAuditActionLabel(event.action),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        StatusChip(
          label: _instanceAdminAuditResultLabel(event.result),
          tone: event.result == 'success'
              ? context.palette.lime
              : context.palette.red,
        ),
        const SizedBox(height: 8),
        AdminField(
          l10n.occurredAt,
          adminDate(context, event.occurredAt, time: true),
        ),
        AdminField(
          l10n.source,
          event.source == 'maintenance' ? l10n.maintenance : 'API',
        ),
        AdminField(l10n.eventId, event.eventId, id: true),
        AdminField(l10n.resourceType, event.resourceType, id: true),
        AdminField(
          l10n.resourceIdHmacSha256,
          event.resourceIdHmac ?? '—',
          id: true,
        ),
        AdminField(l10n.actorUserId, event.actorUserId ?? '—', id: true),
        AdminField(l10n.actorDeviceId, event.actorDeviceId ?? '—', id: true),
      ],
    );
  }
}
