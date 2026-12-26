// Organization roles describe the directory. They never confer permissions
// on the active Vault, whose member actions stay in the Vault dialog.
import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart';
import '../../l10n/l10n.dart';
import '../app_theme.dart';
import '../surfaces.dart';
import 'organizations_page.dart';

class MemberCard extends StatelessWidget {
  const MemberCard({
    required this.name,
    required this.subtitle,
    this.actions = const [],
    super.key,
  });

  final String name;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AppBlock(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      color: palette.surfaceRaised,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (MediaQuery.sizeOf(context).width >= 400) ...[
                CircleAvatar(
                  radius: 18,
                  backgroundColor: palette.accentContainer,
                  foregroundColor: palette.onAccentContainer,
                  child: Text(name.characters.take(1).toString().toUpperCase()),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: palette.muted, height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
          ...actions,
        ],
      ),
    );
  }
}

class MemberHeading extends StatelessWidget {
  const MemberHeading({
    required this.title,
    required this.team,
    this.subtitle,
    this.onTap,
    super.key,
  });

  final String title;
  final bool team;
  final String? subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(
        children: [
          Icon(
            team ? Icons.groups_rounded : Icons.folder_outlined,
            size: 20,
            color: context.palette.accentText,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: context.palette.muted),
                  ),
              ],
            ),
          ),
          if (onTap != null) const Icon(Icons.chevron_right_rounded),
        ],
      ),
    ),
  );
}

/// One read per organization and one distribution read per owned team
/// Vault. Retain only the waiting status, never device cards or keys.
class OrganizationMembers extends StatefulWidget {
  const OrganizationMembers({required this.app, super.key});
  final AppController app;

  @override
  State<OrganizationMembers> createState() => _OrganizationMembersState();
}

class _OrganizationMembersState extends State<OrganizationMembers> {
  late final service = CloudAccessService(widget.app);
  late final auth = widget.app.authScopeToken;
  late final organizations = service.api.orgs();

  bool get current =>
      mounted &&
      auth == widget.app.authScopeToken &&
      !widget.app.workspaceLocked;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: organizations,
    builder: (context, snapshot) {
      if (!current) return const SizedBox.shrink();
      if (snapshot.hasError) return Text(context.l10n.requestFailed);
      if (!snapshot.hasData) return const LinearProgressIndicator();
      final orgs = (snapshot.data!['organizations'] as List).cast<Map>();
      if (orgs.isEmpty) return Text(context.l10n.cloudAccessNoOrganizations);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final org in orgs)
            _OrganizationGroup(
              key: ValueKey(org['org_id']),
              service: service,
              id: org['org_id'] as String,
              name: org['name'] as String,
              count: org['member_count'] as int,
            ),
        ],
      );
    },
  );
}

class _OrganizationGroup extends StatefulWidget {
  const _OrganizationGroup({
    required this.service,
    required this.id,
    required this.name,
    required this.count,
    super.key,
  });

  final CloudAccessService service;
  final String id;
  final String name;
  final int count;

  @override
  State<_OrganizationGroup> createState() => _OrganizationGroupState();
}

class _OrganizationGroupState extends State<_OrganizationGroup> {
  AppController get app => widget.service.app;
  late final auth = app.authScopeToken;
  late Future<Map<String, dynamic>> detail = _load();

  bool get current =>
      mounted && auth == app.authScopeToken && !app.workspaceLocked;

  final pending = <String, List<({String vault, String status})>>{};
  bool unavailable = false;

  Future<Map<String, dynamic>> _load() async {
    pending.clear();
    unavailable = false;
    final api = widget.service.api;
    final result = await api.org(widget.id);
    if (!current) return result;
    final ids = {
      for (final v in (result['vaults'] as List).cast<Map>()) v['vault_id'],
    };
    for (final vault in app.vaults) {
      if (!ids.contains(vault.id) || vault.role != 'owner') continue;
      try {
        final state = await api.keyDistribution(vault.id);
        if (!current) return result;
        for (final row in (state['pending_additions'] as List).cast<Map>()) {
          (pending[row['user_id'] as String] ??= []).add((
            vault: vault.id,
            status: row['status'] as String,
          ));
        }
      } catch (_) {
        if (!current) return result;
        unavailable = true;
      }
    }
    return result;
  }

  Future<void> _open() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            OrganizationDetailPage(service: widget.service, orgId: widget.id),
      ),
    );
    if (current) setState(() => detail = _load());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final vaults = [
      for (final v in app.vaults)
        if (app.vaultOrganization(v.id)?.id == widget.id)
          app.vaultNameFor(v.id),
    ];
    return FutureBuilder(
      future: detail,
      builder: (context, snapshot) {
        if (!current) return const SizedBox.shrink();
        final org = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final members = (org?['members'] as List? ?? const []).cast<Map>();
        final teams = (org?['teams'] as List? ?? const []).cast<Map>();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MemberHeading(
              title:
                  '${org?['name'] ?? widget.name} · ${l10n.offboardMemberCount(org == null ? widget.count : members.length)}',
              team: true,
              onTap: _open,
              subtitle: vaults.isEmpty
                  ? null
                  : '${l10n.teamVaultsHeading} · ${vaults.join(' · ')}',
            ),
            if (snapshot.hasError || unavailable)
              Text(
                l10n.requestFailed,
                style: TextStyle(color: context.palette.orange),
              )
            else if (org == null)
              const LinearProgressIndicator(),
            for (final member in members)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: MemberCard(
                  key: ValueKey(
                    'organization-member-${widget.id}-${member['user_id']}',
                  ),
                  name: member['username'] as String,
                  subtitle: [
                    [
                      organizationRoleLabel(context, '${member['role']}'),
                      for (final team in teams)
                        if ((team['member_user_ids'] as List).contains(
                          member['user_id'],
                        ))
                          l10n.cloudAccessTeamLabel('${team['name']}'),
                    ].join(' · '),
                    for (final item in pending[member['user_id']] ?? const [])
                      '${app.vaultNameFor(item.vault)} · ${switch (item.status) {
                        'waiting_for_device' => l10n.cloudAccessWaitingForDevice,
                        'waiting_for_recipient' => l10n.cloudAccessWaitingForRecipient,
                        'role_differs' => l10n.cloudAccessRoleDiffers,
                        _ => l10n.cloudAccessWaitingForOwner,
                      }}',
                  ].join('\n'),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Read secondary Vaults without changing the active Vault's ACL or presence.
class OtherVaultMembers extends StatefulWidget {
  const OtherVaultMembers({
    required this.app,
    required this.vaultId,
    super.key,
  });
  final AppController app;
  final String vaultId;

  @override
  State<OtherVaultMembers> createState() => _OtherVaultMembersState();
}

class _OtherVaultMembersState extends State<OtherVaultMembers> {
  late final members = widget.app.api!.vaultMembers(widget.vaultId);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: members,
    builder: (context, snapshot) {
      final l10n = context.l10n;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MemberHeading(
            title: widget.app.vaultNameFor(widget.vaultId),
            team: false,
          ),
          if (snapshot.hasError)
            Text(l10n.requestFailed)
          else if (!snapshot.hasData)
            const LinearProgressIndicator()
          else
            for (final row in snapshot.data!)
              if (row['state'] == 'active')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: MemberCard(
                    name: (row['username'] ?? row['user_id']) as String,
                    subtitle: switch (row['role']) {
                      'owner' => l10n.cloudAccessOrgRoleOwner,
                      'editor' => l10n.cloudAccessRoleEditor,
                      _ => l10n.cloudAccessRoleViewer,
                    },
                  ),
                ),
        ],
      );
    },
  );
}
