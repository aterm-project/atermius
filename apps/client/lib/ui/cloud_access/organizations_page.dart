// Organization management and joining. Organization data is visible to the
// server; joining never grants Vault keys by itself.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/api_client.dart' show ApiException;
import '../../app_controller.dart';
import '../../cloud/cloud_access_crypto.dart';
import '../../cloud/cloud_access_service.dart';
import '../../cloud/pending_cloud_link.dart';
import '../../credential_visibility/sensitive_clipboard.dart';
import '../../l10n/l10n.dart';
import '../admin_offboarding.dart';
import '../app_density.dart';
import '../app_menu.dart';
import '../app_notice.dart';
import '../app_theme.dart';
import 'cloud_access_common.dart';
import 'organization_activity.dart';
import 'organization_dialog.dart';
import 'organization_todo.dart';
import 'team_vaults.dart';
import '../app_motion.dart';

/// Extracts a join token from a pasted `…/join#o1.<token>` link or raw token.
String? parseOrgJoinToken(String input) {
  final text = input.trim();
  final hash = text.indexOf('#$orgJoinFragmentPrefix');
  final token = hash >= 0
      ? text.substring(hash + 1 + orgJoinFragmentPrefix.length)
      : text.startsWith(orgJoinFragmentPrefix)
      ? text.substring(orgJoinFragmentPrefix.length)
      : text;
  return RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token) ? token : null;
}

/// An entry with a known organization opens its management dialog directly.
Future<void> showOrganizationsDialog(
  BuildContext context, {
  required CloudAccessService<AppController> service,
  String? orgId,
}) => showAppDialog<void>(
  context: context,
  builder: (context) {
    // The page State also opens forms, so install the opaque dialog theme
    // above it for invitation, rename and confirmation dialogs.
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        dialogTheme: theme.dialogTheme.copyWith(
          backgroundColor: context.palette.surface,
        ),
      ),
      child: orgId == null
          ? OrganizationsPage(service: service)
          : OrganizationDetailPage(service: service, orgId: orgId),
    );
  },
);

/// Keep the small set of sections mounted when scrolling. In particular,
/// returning to the top must not restart the pending-tasks request.
class _OrganizationSections extends StatelessWidget {
  const _OrganizationSections({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

class OrganizationsPage extends StatefulWidget {
  const OrganizationsPage({
    required this.service,
    this.initialJoinToken,
    super.key,
  });
  final CloudAccessService<AppController> service;
  final String? initialJoinToken;

  @override
  State<OrganizationsPage> createState() => _OrganizationsPageState();
}

class _OrganizationsPageState extends State<OrganizationsPage> {
  List<Map<String, dynamic>> orgs = const [];
  bool canCreate = false;
  String? error;
  String? notice;
  bool loading = true;
  final join = TextEditingController();
  Map<String, dynamic>? inspected;

  CloudAccessService<AppController> get service => widget.service;

  @override
  void initState() {
    super.initState();
    final pending = widget.initialJoinToken ?? PendingCloudLink.takeJoinToken();
    if (pending != null) {
      join.text = '$orgJoinFragmentPrefix$pending';
      unawaited(_inspect());
    }
    unawaited(_load());
    unawaited(_receiveTeamVaults());
  }

  /// Opening this page picks up team Vault keys that owners delivered to
  /// this device meanwhile, so a member does not have to look for the
  /// "check" button. Quiet unless something actually arrived.
  Future<void> _receiveTeamVaults() async {
    try {
      await service.publishDeviceCard();
      final count = await service.acceptDeliveries();
      await service.app.refreshVaultOrganizations();
      if (mounted && count > 0) {
        setState(() => notice = context.l10n.teamVaultReceived('$count'));
      }
    } catch (_) {
      // Best effort; the explicit check below reports errors.
    }
  }

  @override
  void dispose() {
    join.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final response = await service.api.orgs();
      if (mounted) {
        setState(() {
          orgs = (response['organizations'] as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList();
          canCreate = response['can_create'] == true;
          error = null;
          loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = cloudAccessErrorText(context, e);
          loading = false;
        });
      }
    }
  }

  Future<void> _retry() async {
    setState(() {
      error = null;
      loading = true;
    });
    await _load();
  }

  Future<void> _inspect() async {
    final token = parseOrgJoinToken(join.text);
    if (token == null) {
      setState(() => error = context.l10n.cloudAccessJoinInvalid);
      return;
    }
    try {
      final value = await service.api.inspectInvitation(token);
      if (mounted)
        setState(() {
          inspected = value;
          error = null;
        });
    } catch (e) {
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  Future<void> _accept() async {
    final token = parseOrgJoinToken(join.text);
    if (token == null) return;
    try {
      await service.api.acceptInvitation(token);
      // Make this device addressable for owner-confirmed key delivery.
      await service.publishDeviceCard();
      join.clear();
      if (mounted)
        setState(() {
          inspected = null;
          notice = context.l10n.cloudAccessJoined;
        });
      await _load();
    } catch (e) {
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  Future<void> _create() async {
    final name = await _askText(
      context,
      context.l10n.cloudAccessNewOrganization,
      context.l10n.cloudAccessOrganizationName,
    );
    if (name == null || name.isEmpty) return;
    try {
      await service.api.createOrg(name);
      await _load();
    } catch (e) {
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  Future<void> _checkDeliveries() async {
    try {
      await service.publishDeviceCard();
      final count = await service.acceptDeliveries();
      await service.app.refreshVaultOrganizations();
      if (mounted)
        setState(
          () => notice = context.l10n.cloudAccessDeliveriesAccepted(count),
        );
    } catch (e) {
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return OrganizationDialog(
      title: l10n.cloudAccessOrganizations,
      icon: Icons.apartment_rounded,
      body: _OrganizationSections(
        children: [
          if (notice != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                notice!,
                style: TextStyle(color: context.palette.accentText),
              ),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(error!, style: TextStyle(color: context.palette.red)),
            ),
          OrganizationSection(
            icon: Icons.link_rounded,
            title: l10n.cloudAccessJoinOrganization,
            children: [
              // Side by side, the field is too narrow for its label on a
              // phone.
              LayoutBuilder(
                builder: (context, constraints) {
                  final field = TextField(
                    controller: join,
                    onSubmitted: (_) => _inspect(),
                    decoration: InputDecoration(
                      labelText: l10n.cloudAccessJoinLinkField,
                    ),
                  );
                  final review = OutlinedButton(
                    onPressed: _inspect,
                    child: Text(l10n.cloudAccessReview),
                  );
                  return constraints.maxWidth < 360
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [field, const SizedBox(height: 6), review],
                        )
                      : Row(
                          children: [
                            Expanded(child: field),
                            const SizedBox(width: 8),
                            review,
                          ],
                        );
                },
              ),
              if (inspected != null)
                Card(
                  margin: const EdgeInsets.only(top: 8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ListTile(
                          title: Text('${inspected!['name']}'),
                          subtitle: Text(
                            l10n.cloudAccessJoinSummary(
                              '${inspected!['invited_by']}',
                              organizationRoleLabel(
                                context,
                                '${inspected!['role']}',
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: FilledButton(
                              onPressed: _accept,
                              child: Text(l10n.cloudAccessJoin),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          OrganizationSection(
            icon: Icons.key_outlined,
            tone: context.palette.complement,
            title: l10n.cloudAccessSharedVaultKeys,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _checkDeliveries,
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: Text(l10n.cloudAccessCheckDeliveries),
                ),
              ),
            ],
          ),
          OrganizationSection(
            icon: Icons.domain_outlined,
            tone: context.palette.tools,
            title: l10n.cloudAccessYourOrganizations,
            trailing: canCreate
                ? FilledButton.icon(
                    onPressed: _create,
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(l10n.cloudAccessNewOrganization),
                  )
                : null,
            children: [
              if (loading)
                const LinearProgressIndicator()
              else if (orgs.isEmpty && error != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(l10n.retry),
                  ),
                )
              else if (orgs.isEmpty)
                Text(
                  l10n.cloudAccessNoOrganizations,
                  style: TextStyle(color: context.palette.muted),
                ),
              for (final org in orgs)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.apartment_outlined),
                    title: Text('${org['name']}'),
                    subtitle: Text(
                      '${organizationRoleLabel(context, '${org['role']}')} · ${l10n.offboardMemberCount(org['member_count'] as int)}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await showOrganizationsDialog(
                        context,
                        service: service,
                        orgId: org['org_id'] as String,
                      );
                      if (!mounted) return;
                      await _load();
                    },
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String organizationRoleLabel(BuildContext context, String role) =>
    switch (role) {
      'owner' => context.l10n.cloudAccessOrgRoleOwner,
      'admin' => context.l10n.cloudAccessOrgRoleAdmin,
      'editor' => context.l10n.orgMemberEditor,
      _ => context.l10n.cloudAccessOrgRoleMember,
    };

String _invitationStatus(BuildContext context, String status) =>
    switch (status) {
      'pending' => context.l10n.orgManageStatusPending,
      'accepted' => context.l10n.orgManageStatusAccepted,
      'revoked' => context.l10n.cloudAccessStatusRevoked,
      'expired' => context.l10n.cloudAccessStatusExpired,
      _ => status,
    };

Future<String?> _askText(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
}) => showAppDialog<String>(
  context: context,
  builder: (context) =>
      _NameDialog(title: title, label: label, initial: initial),
);

/// Owns its field's controller, so that it lives until the dialog has
/// animated out.
class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.label,
    required this.initial,
  });
  final String title;
  final String label;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initial.length,
    );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, controller.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: controller,
      autofocus: true,
      decoration: InputDecoration(labelText: widget.label),
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.cloudAccessCancel),
      ),
      FilledButton(onPressed: _save, child: Text(context.l10n.cloudAccessSave)),
    ],
  );
}

class OrganizationDetailPage extends StatefulWidget {
  const OrganizationDetailPage({
    required this.service,
    required this.orgId,
    super.key,
  });
  final CloudAccessService<AppController> service;
  final String orgId;

  @override
  State<OrganizationDetailPage> createState() => _OrganizationDetailPageState();
}

class _OrganizationDetailPageState extends State<OrganizationDetailPage> {
  Map<String, dynamic>? org;
  List<Map<String, dynamic>> invitations = const [];
  String? error;
  String? joinLink;

  /// Grows with every read of the organization.
  int generation = 0;
  bool creatingTeam = false;

  CloudAccessService<AppController> get service => widget.service;
  bool get manager => org?['role'] == 'owner' || org?['role'] == 'admin';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final detail = await service.api.org(widget.orgId);
      unawaited(service.app.refreshVaultOrganizations());
      var invites = const <Map<String, dynamic>>[];
      if (detail['role'] == 'owner' || detail['role'] == 'admin') {
        invites =
            ((await service.api.invitations(widget.orgId))['invitations']
                    as List)
                .map((e) => Map<String, dynamic>.from(e as Map))
                .toList();
      }
      if (mounted)
        setState(() {
          org = detail;
          invitations = invites;
          error = null;
          generation++;
        });
    } catch (e) {
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _load();
    } catch (e) {
      // Edited elsewhere meanwhile: show the team as it is now.
      if (e is ApiException && e.code == 'TEAM_REVISION_CONFLICT') {
        await _load();
      }
      if (mounted) setState(() => error = cloudAccessErrorText(context, e));
    }
  }

  /// Like [_run] for renaming and deleting: the action may start far from
  /// the error line, so failures are shown as a notice, and what changed
  /// elsewhere is reloaded.
  Future<bool> _manage(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (e) {
      if (!mounted) return false;
      AppNotices.of(context).show(cloudAccessErrorText(context, e));
      await _load();
      return false;
    }
  }

  Future<void> _createTeam() async {
    final l10n = context.l10n;
    final name = await _askText(
      context,
      l10n.cloudAccessNewTeam,
      l10n.cloudAccessTeamName,
    );
    if (name == null || name.isEmpty || !mounted) return;
    // Busy until the list shows the new team.
    setState(() => creatingTeam = true);
    await _run(() => service.api.createTeam(widget.orgId, name));
    if (mounted) setState(() => creatingTeam = false);
  }

  Future<void> _offboard(Map member) async {
    await showOffboardingPanel(
      context,
      app: service.app,
      userId: member['user_id'] as String,
      username: '${member['username']}',
      orgId: widget.orgId,
    );
    if (mounted) await _load();
  }

  Future<void> _renameOrg() async {
    final l10n = context.l10n;
    final current = '${org!['name']}';
    final revision = org!['revision'] as int;
    final name = await _askText(
      context,
      l10n.orgManageRenameOrg,
      l10n.cloudAccessOrganizationName,
      initial: current,
    );
    if (name == null || name.isEmpty || name == current) return;
    if (await _manage(
      () => service.api.renameOrg(widget.orgId, name, revision),
    )) {
      await _load();
    }
  }

  Future<void> _deleteOrg() async {
    final l10n = context.l10n;
    if (!await confirmCloudAction(
      context,
      title: l10n.orgManageDeleteOrgTitle('${org!['name']}'),
      message: l10n.orgManageDeleteOrgMessage,
      action: l10n.orgManageDelete,
    )) {
      return;
    }
    if (await _manage(() => service.api.deleteOrg(widget.orgId)) && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _renameTeam(Map team) async {
    final l10n = context.l10n;
    final current = '${team['name']}';
    final name = await _askText(
      context,
      l10n.orgManageRenameTeam,
      l10n.cloudAccessTeamName,
      initial: current,
    );
    if (name == null || name.isEmpty || name == current) return;
    if (await _manage(
      () => service.api.renameTeam(
        widget.orgId,
        team['team_id'] as String,
        name,
        team['revision'] as int,
      ),
    )) {
      await _load();
    }
  }

  Future<void> _deleteTeam(Map team) async {
    final l10n = context.l10n;
    if (!await confirmCloudAction(
      context,
      title: l10n.orgManageDeleteTeamTitle('${team['name']}'),
      message: l10n.orgManageDeleteTeamMessage('${team['name']}'),
      action: l10n.orgManageDelete,
    )) {
      return;
    }
    if (await _manage(
      () => service.api.deleteTeam(widget.orgId, team['team_id'] as String),
    )) {
      await _load();
    }
  }

  Future<void> _invite() async {
    final l10n = context.l10n;
    final username = TextEditingController();
    var role = 'member';
    String? teamId;
    final teams = (org?['teams'] as List? ?? const []).cast<Map>();
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          scrollable: true,
          title: Text(l10n.cloudAccessInviteMember),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: username,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: l10n.cloudAccessInviteUsername,
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                borderRadius: dropdownRadius(context),
                isExpanded: true,
                initialValue: role,
                decoration: InputDecoration(labelText: l10n.cloudAccessRole),
                items: [
                  DropdownMenuItem(
                    value: 'member',
                    child: Text(l10n.cloudAccessOrgRoleMember),
                  ),
                  if (org?['organization_roles_v1'] == true)
                    DropdownMenuItem(
                      value: 'editor',
                      child: Text(l10n.orgMemberEditor),
                    ),
                  DropdownMenuItem(
                    value: 'admin',
                    child: Text(l10n.cloudAccessOrgRoleAdmin),
                  ),
                ],
                onChanged: (value) => setDialog(() => role = value ?? 'member'),
              ),
              if (teams.isNotEmpty) const SizedBox(height: 10),
              if (teams.isNotEmpty)
                DropdownButtonFormField<String?>(
                  borderRadius: dropdownRadius(context),
                  isExpanded: true,
                  initialValue: teamId,
                  decoration: InputDecoration(
                    labelText: l10n.cloudAccessInitialTeam,
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                      value: null,
                      child: Text(l10n.cloudAccessNoTeam),
                    ),
                    for (final team in teams)
                      DropdownMenuItem<String?>(
                        value: team['team_id'] as String,
                        child: Text(
                          '${team['name']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setDialog(() => teamId = value),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cloudAccessCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.cloudAccessCreateInvitation),
            ),
          ],
        ),
      ),
    );
    final name = username.text.trim();
    if (ok != true) return;
    await _run(() async {
      final created = await service.api.createInvitation(
        widget.orgId,
        role: role,
        username: name.isEmpty ? null : name,
        teamId: teamId,
      );
      final origin = Uri.parse(service.app.api!.baseUrl);
      final base = Uri(
        scheme: origin.scheme,
        host: origin.host,
        port: origin.hasPort ? origin.port : null,
      ).toString();
      setState(
        () => joinLink = '$base/join#$orgJoinFragmentPrefix${created['token']}',
      );
    });
  }

  Future<void> _editTeam(Map team) async {
    final members = (org?['members'] as List).cast<Map>();
    final selected = Set<String>.from(
      (team['member_user_ids'] as List).cast<String>(),
    );
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(context.l10n.cloudAccessTeamMembers('${team['name']}')),
          content: SizedBox(
            width: appDialogWidth(context, 420),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final member in members)
                  CheckboxListTile(
                    dense: true,
                    value: selected.contains(member['user_id']),
                    title: Text('${member['username']}'),
                    onChanged: (value) => setDialog(
                      () => value == true
                          ? selected.add(member['user_id'] as String)
                          : selected.remove(member['user_id']),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cloudAccessCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.cloudAccessSave),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      await _run(
        () => service.api.setTeamMembers(
          widget.orgId,
          team['team_id'] as String,
          selected.toList(),
          team['revision'] as int,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final o = org;
    final myId = service.app.account?.accountId;
    return OrganizationDialog(
      title: o == null ? l10n.cloudAccessOrganizations : '${o['name']}',
      icon: Icons.apartment_rounded,
      actions: [
        if (manager)
          PopupMenuButton<String>(
            key: const ValueKey('org-actions'),
            tooltip: l10n.orgManageActions,
            icon: Icon(appMoreIcon(context)),
            onSelected: (value) =>
                value == 'rename' ? _renameOrg() : _deleteOrg(),
            itemBuilder: (context) => [
              appMenuItem(context, value: 'rename', child: Text(l10n.orgManageRename)),
              if (o?['role'] == 'owner')
                appMenuItem(
                  context,
                  value: 'delete',
                  child: Text(
                    l10n.orgManageDeleteOrg,
                    style: TextStyle(color: context.palette.red),
                  ),
                ),
            ],
          ),
      ],
      body: o == null
          ? SingleChildScrollView(
              child: error == null
                  ? const SizedBox(
                      height: 180,
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(error!, textAlign: TextAlign.center),
                          const SizedBox(height: 10),
                          TextButton.icon(
                            onPressed: () {
                              setState(() => error = null);
                              unawaited(_load());
                            },
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
            )
          : _OrganizationSections(
              children: [
                if (error != null)
                  Text(error!, style: TextStyle(color: context.palette.red)),
                if (manager && service.app.instanceRolesAvailable)
                  OrganizationTodoSection(
                    service: service,
                    orgId: widget.orgId,
                    generation: generation,
                  ),
                if (joinLink != null)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l10n.cloudAccessInvitationReady,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          FilledButton.icon(
                            onPressed: () {
                              // The invitation link grants membership.
                              SensitiveClipboard.markSecret(joinLink!);
                              unawaited(
                                Clipboard.setData(
                                  ClipboardData(text: joinLink!),
                                ),
                              );
                            },
                            icon: const Icon(Icons.copy),
                            label: Text(l10n.cloudAccessCopyInvitation),
                          ),
                          Text(
                            l10n.cloudAccessShownOnce,
                            style: TextStyle(
                              color: context.palette.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                OrganizationSection(
                  icon: Icons.people_outline_rounded,
                  title: l10n.cloudAccessMembers,
                  trailing: manager
                      ? FilledButton.icon(
                          onPressed: _invite,
                          icon: const Icon(Icons.person_add_alt, size: 18),
                          label: Text(l10n.cloudAccessInviteMember),
                        )
                      : null,
                  children: [
                    for (final member in (o['members'] as List).cast<Map>())
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: MediaQuery.sizeOf(context).width < 480
                            ? null
                            : ExcludeSemantics(
                                child: CircleAvatar(
                                  radius: 16,
                                  backgroundColor:
                                      context.palette.accentContainer,
                                  foregroundColor:
                                      context.palette.onAccentContainer,
                                  child: Text(
                                    '${member['username']}'.characters
                                        .take(1)
                                        .toString()
                                        .toUpperCase(),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                        title: Text('${member['username']}'),
                        subtitle: Text(
                          organizationRoleLabel(context, '${member['role']}'),
                          style: TextStyle(color: context.palette.muted),
                        ),
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            if (manager &&
                                member['user_id'] != myId &&
                                (member['role'] != 'owner' ||
                                    o['role'] == 'owner'))
                              PopupMenuButton<String>(
                                tooltip: l10n.cloudAccessRole,
                                icon: Icon(appMoreIcon(context)),
                                onSelected: (role) => role == 'offboard'
                                    ? _offboard(member)
                                    : _run(
                                        () => service.api.setMemberRole(
                                          widget.orgId,
                                          member['user_id'] as String,
                                          role,
                                        ),
                                      ),
                                itemBuilder: (context) => [
                                  for (final role in [
                                    'member',
                                    if (o['organization_roles_v1'] == true)
                                      'editor',
                                    'admin',
                                  ])
                                    appMenuItem(
                                      context,
                                      value: role,
                                      child: Text(
                                        organizationRoleLabel(context, role),
                                      ),
                                    ),
                                  if (o['role'] == 'owner' &&
                                      member['role'] != 'owner') ...[
                                    const PopupMenuDivider(),
                                    appMenuItem(
                                      context,
                                      value: 'owner',
                                      child: Text(l10n.adminOrgMakeOwner),
                                    ),
                                  ],
                                  if (service.app.instanceRolesAvailable &&
                                      (o['role'] == 'owner' ||
                                          member['role'] != 'owner'))
                                    appMenuItem(
                                      context,
                                      value: 'offboard',
                                      child: Text(
                                        l10n.offboardAction,
                                        style: TextStyle(
                                          color: context.palette.red,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            // Removing somebody else goes through the panel
                            // where the server offers it.
                            if (member['user_id'] == myId ||
                                (manager &&
                                    !service.app.instanceRolesAvailable))
                              IconButton(
                                tooltip: member['user_id'] == myId
                                    ? l10n.cloudAccessLeave
                                    : l10n.cloudAccessRemove,
                                icon: Icon(
                                  Icons.person_remove_outlined,
                                  size: 18,
                                  color: context.palette.red,
                                ),
                                onPressed: () async {
                                  if (await confirmCloudAction(
                                    context,
                                    title: l10n.cloudAccessRemoveMemberTitle,
                                    message:
                                        l10n.cloudAccessRemoveMemberMessage,
                                    action: l10n.cloudAccessRemove,
                                  )) {
                                    await _run(
                                      () => service.api.removeMember(
                                        widget.orgId,
                                        member['user_id'] as String,
                                      ),
                                    );
                                  }
                                },
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
                OrganizationSection(
                  icon: Icons.groups_outlined,
                  tone: context.palette.tools,
                  title: l10n.cloudAccessTeams,
                  trailing: manager
                      ? TextButton.icon(
                          key: const ValueKey('org-team-new'),
                          onPressed: creatingTeam ? null : _createTeam,
                          icon: creatingTeam
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.add, size: 18),
                          label: Text(l10n.cloudAccessNewTeam),
                        )
                      : null,
                  children: [
                    if ((o['teams'] as List).isEmpty)
                      Text(
                        l10n.orgManageNoTeams,
                        style: TextStyle(color: context.palette.muted),
                      ),
                    for (final team in (o['teams'] as List).cast<Map>())
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.groups_outlined, size: 18),
                        title: Text('${team['name']}'),
                        subtitle: Text(
                          l10n.offboardMemberCount(
                            (team['member_user_ids'] as List).length,
                          ),
                        ),
                        onTap: manager ? () => _editTeam(team) : null,
                        trailing: manager
                            ? PopupMenuButton<String>(
                                key: ValueKey(
                                  'org-team-actions-${team['team_id']}',
                                ),
                                tooltip: l10n.orgManageTeamActions,
                                icon: Icon(appMoreIcon(context)),
                                onSelected: (value) => switch (value) {
                                  'members' => _editTeam(team),
                                  'rename' => _renameTeam(team),
                                  _ => _deleteTeam(team),
                                },
                                itemBuilder: (context) => [
                                  appMenuItem(
                                    context,
                                    value: 'members',
                                    child: Text(l10n.orgManageMembers),
                                  ),
                                  appMenuItem(
                                    context,
                                    value: 'rename',
                                    child: Text(l10n.orgManageRename),
                                  ),
                                  appMenuItem(
                                    context,
                                    value: 'delete',
                                    child: Text(
                                      l10n.orgManageDelete,
                                      style: TextStyle(
                                        color: context.palette.red,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : null,
                      ),
                  ],
                ),
                OrganizationTeamVaultsSection(
                  service: service,
                  orgId: widget.orgId,
                  manager: manager,
                  attached: (o['vaults'] as List? ?? const []).cast<Map>(),
                  onOpened: () {
                    if (mounted) {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                    }
                  },
                ),
                if (manager)
                  OrganizationSection(
                    icon: Icons.mail_outline_rounded,
                    tone: context.palette.activity,
                    title: l10n.cloudAccessInvitations,
                    children: [
                      if (invitations.isEmpty)
                        Text(
                          l10n.orgManageNoInvitations,
                          style: TextStyle(color: context.palette.muted),
                        ),
                      for (final invite in invitations)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${invite['intended_username'] ?? l10n.cloudAccessAnyAccount} · ${organizationRoleLabel(context, '${invite['role']}')}',
                          ),
                          subtitle: Text(
                            '${_invitationStatus(context, '${invite['status']}')} · ${l10n.cloudAccessValidUntil(cloudAccessShortTime(context, invite['expires_at'] as String?))}',
                          ),
                          trailing: invite['status'] == 'pending'
                              ? TextButton(
                                  onPressed: () => _run(
                                    () => service.api.revokeInvitation(
                                      widget.orgId,
                                      invite['invitation_id'] as String,
                                    ),
                                  ),
                                  child: Text(l10n.cloudAccessRevoke),
                                )
                              : null,
                        ),
                    ],
                  ),
                if (manager && service.organizationsV2Available)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      key: const ValueKey('org-activity'),
                      leading: Icon(
                        Icons.history,
                        size: 19,
                        color: context.palette.activity,
                      ),
                      title: Text(l10n.orgManageActivity),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => showAppDialog<void>(
                        context: context,
                        builder: (_) => OrganizationActivityPage(
                          service: service,
                          orgId: widget.orgId,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Account-page entry point (narrow hook).
class CloudAccessAccountCard extends StatelessWidget {
  const CloudAccessAccountCard({required this.service, super.key});
  final CloudAccessService<AppController> service;

  @override
  Widget build(BuildContext context) {
    if (!service.organizationsAvailable && !service.linksAvailable)
      return const SizedBox.shrink();
    final l10n = context.l10n;
    final pendingJoin = PendingCloudLink.hasJoinToken;
    return Card(
      child: ListTile(
        leading: Icon(
          Icons.apartment_outlined,
          color: pendingJoin ? context.palette.accent : null,
        ),
        title: Text(l10n.cloudAccessOrganizations),
        subtitle: Text(
          pendingJoin
              ? l10n.cloudAccessPendingJoin
              : l10n.cloudAccessOrganizationsSubtitle,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: service.organizationsAvailable
            ? () => showOrganizationsDialog(context, service: service)
            : null,
      ),
    );
  }
}
