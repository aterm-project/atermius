// The activity log of one organization, for its owners and admins.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart';
import '../../l10n/l10n.dart';
import '../app_theme.dart';
import 'cloud_access_common.dart';
import 'organization_dialog.dart';

class OrganizationActivityPage extends StatefulWidget {
  const OrganizationActivityPage({
    required this.service,
    required this.orgId,
    super.key,
  });
  final CloudAccessService<AppController> service;
  final String orgId;

  @override
  State<OrganizationActivityPage> createState() =>
      _OrganizationActivityPageState();
}

class _OrganizationActivityPageState extends State<OrganizationActivityPage> {
  final List<Map<String, dynamic>> events = [];
  int? nextBefore;
  bool busy = true;
  bool loaded = false;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final page = await widget.service.api.orgAudit(
        widget.orgId,
        before: nextBefore,
      );
      if (!mounted) return;
      setState(() {
        events.addAll(
          (page['events'] as List).map(
            (e) => Map<String, dynamic>.from(e as Map),
          ),
        );
        nextBefore = page['next_before'] as int?;
        loaded = true;
        busy = false;
        error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = cloudAccessErrorText(context, e);
        });
      }
    }
  }

  void _more() {
    setState(() => busy = true);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = TextStyle(color: context.palette.muted, fontSize: 12);
    return OrganizationDialog(
      title: l10n.orgManageActivity,
      icon: Icons.history_rounded,
      body: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          if (loaded && events.isEmpty)
            Text(l10n.orgManageActivityEmpty, style: muted),
          for (final event in events)
            ListTile(
              key: ValueKey('org-event-${event['event_id']}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                organizationEventText(
                  context,
                  event,
                  vaultName: widget.service.app.vaultNameFor,
                ),
              ),
              subtitle: Text(
                [
                  cloudAccessShortTime(
                    context,
                    event['occurred_at'] as String?,
                  ),
                  if (event['role'] != null) _role(context, '${event['role']}'),
                  // The sentence of a grant names who, not which Vault.
                  if ('${event['action']}'.startsWith('org.grant_') &&
                      event['vault_id'] != null)
                    widget.service.app.vaultNameFor('${event['vault_id']}'),
                ].join(' · '),
                style: muted,
              ),
            ),
          if (error != null)
            Text(error!, style: TextStyle(color: context.palette.red)),
          if (busy)
            const LinearProgressIndicator()
          else if (nextBefore != null || error != null)
            Center(
              child: TextButton(
                key: const ValueKey('org-activity-more'),
                onPressed: _more,
                child: Text(
                  error != null ? l10n.retry : l10n.orgManageActivityMore,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _role(BuildContext context, String role) => switch (role) {
  'owner' => context.l10n.cloudAccessOrgRoleOwner,
  'admin' => context.l10n.cloudAccessOrgRoleAdmin,
  'member' => context.l10n.cloudAccessOrgRoleMember,
  'viewer' => context.l10n.cloudAccessRoleViewer,
  'editor' => context.l10n.cloudAccessRoleEditor,
  _ => role,
};

/// One sentence for an audit event. The server knows no Vault names, so
/// [vaultName] gives what this account calls the Vault; deleted things have no
/// name left and show their short ID.
String organizationEventText(
  BuildContext context,
  Map<String, dynamic> event, {
  required String Function(String vaultId) vaultName,
}) {
  final l10n = context.l10n;
  final actor = event['actor_username'] as String? ?? '—';
  final id = event['subject_id'] as String?;
  var subject =
      event['subject_name'] as String? ??
      (id == null ? '—' : id.substring(0, id.length < 8 ? id.length : 8));
  final action = '${event['action']}';
  if (event['subject_type'] == 'vault' && id != null) {
    // The sentence already says "Vault"; the fallback name would repeat it.
    final name = vaultName(id);
    if (name != l10n.vaultSubstring(subject)) subject = name;
  }
  if (action.startsWith('org.grant_') && event['subject_type'] == 'team') {
    subject = l10n.cloudAccessTeamLabel(subject);
  }
  return switch (action) {
    'org.created' => l10n.orgManageEventCreated(actor),
    'org.renamed' => l10n.orgManageEventRenamed(actor),
    'org.member_role_changed' => l10n.orgManageEventRoleChanged(actor, subject),
    'org.membership_added' => l10n.adminOrgMembershipEvent(actor, subject),
    'org.member_removed' => l10n.orgManageEventMemberRemoved(actor, subject),
    'org.member_left' => l10n.orgManageEventMemberLeft(actor),
    'org.owner_set_by_admin' => l10n.orgManageEventOwnerSet(actor, subject),
    'org.invitation_created' => l10n.orgManageEventInviteCreated(
      actor,
      subject,
    ),
    'org.invitation_accepted' => l10n.orgManageEventInviteAccepted(actor),
    'org.invitation_revoked' => l10n.orgManageEventInviteRevoked(
      actor,
      subject,
    ),
    'org.vault_attached' => l10n.orgManageEventVaultAttached(actor, subject),
    'org.vault_detached' => l10n.orgManageEventVaultDetached(actor, subject),
    'org.grant_set' => l10n.orgManageEventGrantSet(actor, subject),
    'org.grant_removed' => l10n.orgManageEventGrantRemoved(actor, subject),
    'team.created' => l10n.orgManageEventTeamCreated(actor, subject),
    'team.renamed' => l10n.orgManageEventTeamRenamed(actor, subject),
    'team.deleted' => l10n.orgManageEventTeamDeleted(actor, subject),
    'team.members_replaced' => l10n.orgManageEventTeamMembers(actor, subject),
    _ => action,
  };
}
