import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../cloud/cloud_access_service.dart';
import '../cloud/cloud_access_crypto.dart';
import '../credential_visibility/sensitive_clipboard.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_reauth.dart';
import 'admin_table.dart';
import 'app_density.dart';
import 'app_menu.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'cloud_access/cloud_access_common.dart';
import 'ios_native/ios_native.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'surfaces.dart';

part 'admin_organization_picker.dart';

/// The `/admin/organizations` section: every organization of the instance as
/// a table; a row opens its details and owner actions in a side sheet.
///
/// Key it by account and server: what it loaded belongs to one scope.
class AdminOrganizationsSection extends StatefulWidget {
  const AdminOrganizationsSection({required this.app, super.key});

  final AppController app;

  @override
  State<AdminOrganizationsSection> createState() =>
      _AdminOrganizationsSectionState();
}

/// The server and account a request was made for.
class _Scope {
  _Scope(this.app)
    : client = app.api,
      token = app.authScopeToken,
      accountId = app.currentAccountId;

  final AppController app;
  final Object? client;
  final Object token;
  final String? accountId;

  bool get current =>
      identical(app.api, client) &&
      app.authScopeToken == token &&
      app.currentAccountId == accountId &&
      app.canInstance(InstanceCapability.organizationsRead);
}

class _Organization {
  _Organization(Map<String, dynamic> json)
    : id = json['org_id'] as String,
      name = json['name'] as String,
      createdAt = DateTime.parse(json['created_at'] as String),
      memberCount = json['member_count'] as int,
      teamCount = json['team_count'] as int,
      vaultCount = json['vault_count'] as int,
      activeOwnerCount = json['active_owner_count'] as int,
      ownerNames = (json['owner_usernames'] as List).cast<String>();

  final String id;
  final String name;
  final DateTime createdAt;
  final int memberCount;
  final int teamCount;
  final int vaultCount;
  final int activeOwnerCount;
  final List<String> ownerNames;
}

typedef _Member = ({
  String userId,
  String username,
  String role,
  String status,
  Set<String> teamIds,
});

class _Detail {
  _Detail(Map<String, dynamic> json)
    : supportsRoles = json['organization_roles_v1'] == true,
      organization = _Organization(json),
      members = [
        for (final member in _objects(json['members']))
          (
            userId: member['user_id'] as String,
            username: member['username'] as String,
            role: member['role'] as String,
            status: member['status'] as String,
            teamIds: (member['team_ids'] as List? ?? const [])
                .cast<String>()
                .toSet(),
          ),
      ],
      teams = [
        for (final team in _objects(json['teams']))
          (
            id: team['team_id'] as String,
            name: team['name'] as String,
            memberCount: team['member_count'] as int,
          ),
      ],
      vaults = [
        for (final vault in _objects(json['vaults']))
          (
            id: vault['vault_id'] as String,
            ownerName: vault['owner_username'] as String,
          ),
      ];

  final bool supportsRoles;
  final _Organization organization;
  final List<_Member> members;
  final List<({String id, String name, int memberCount})> teams;
  final List<({String id, String ownerName})> vaults;
}

Iterable<Map<String, dynamic>> _objects(Object? list) =>
    (list as List).map((item) => (item as Map).cast<String, dynamic>());

typedef _Page = ({
  List<_Organization> organizations,
  int total,
  int limit,
  int offset,
});

String _count(int value) => NumberFormat.decimalPattern().format(value);

class _AdminOrganizationsSectionState extends State<AdminOrganizationsSection> {
  static const _pageSize = 50;

  _Page? _page;
  Object? _error;
  bool _loading = false;
  int _request = 0;

  /// The organization whose details are open beside the table, if any.
  String? _openId;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    unawaited(_load(0));
  }

  Future<void> _load(int offset) async {
    final scope = _Scope(app);
    if (!scope.current) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    _Page? page;
    Object? error;
    try {
      final json = await CloudAccessService(app).api
          .adminOrganizations(limit: _pageSize, offset: offset);
      page = (
        organizations: [
          for (final item in _objects(json['organizations']))
            _Organization(item),
        ],
        total: json['total'] as int,
        limit: json['limit'] as int,
        offset: json['offset'] as int,
      );
    } catch (caught) {
      error = caught;
    }
    if (!mounted || request != _request || !scope.current) return;
    setState(() {
      _loading = false;
      _error = error;
      if (page != null) _page = page;
    });
  }

  Future<void> _reload() => _load(_page?.offset ?? 0);

  Future<void> _open(_Organization organization) async {
    if (_openId != null) return;
    setState(() => _openId = organization.id);
    await showAppDialog<void>(
      context: context,
      motion: AppDialogMotion.sideSheet,
      builder: (_) => _OrganizationDrawer(
        app: app,
        orgId: organization.id,
        onChanged: () {
          if (mounted) unawaited(_reload());
        },
      ),
    );
    if (mounted) setState(() => _openId = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final page = _page;
    final hasPrevious = page != null && page.offset > 0;
    final hasNext =
        page != null && page.offset + page.organizations.length < page.total;
    return SettingsCards(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(17),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.adminOrgTitle,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('admin_orgs_refresh'),
                      tooltip: l10n.refresh,
                      onPressed: _loading ? null : () => unawaited(_reload()),
                      icon: _loading
                          ? const SizedBox(
                              width: 17,
                              height: 17,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: 12),
                  Text(
                    cloudAccessErrorText(context, error),
                    style: TextStyle(color: palette.red),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('admin_orgs_retry'),
                    onPressed: _loading ? null : () => unawaited(_reload()),
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: Text(l10n.retry),
                  ),
                ],
                if (_loading && page == null) ...[
                  const SizedBox(height: 14),
                  const LinearProgressIndicator(),
                ] else if (page != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    page.total == 0
                        ? l10n.adminOrgEmpty
                        : page.organizations.isEmpty
                        ? l10n.adminOrgEmptyPage
                        : l10n.adminOrgShowing(
                            page.offset + 1,
                            page.offset + page.organizations.length,
                            page.total,
                          ),
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                  if (page.organizations.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _OrganizationsTable(
                      organizations: page.organizations,
                      openId: _openId,
                      onOpen: (organization) => unawaited(_open(organization)),
                    ),
                  ],
                  if (hasPrevious || hasNext) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('admin_orgs_previous'),
                          onPressed: !hasPrevious || _loading
                              ? null
                              : () {
                                  final offset = page.offset - page.limit;
                                  unawaited(_load(offset < 0 ? 0 : offset));
                                },
                          icon: const Icon(Icons.chevron_left_rounded),
                          label: Text(l10n.previous),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('admin_orgs_next'),
                          onPressed: !hasNext || _loading
                              ? null
                              : () =>
                                    unawaited(_load(page.offset + page.limit)),
                          icon: const Icon(Icons.chevron_right_rounded),
                          label: Text(l10n.next),
                        ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Short warning for an organization nobody active can manage.
class _NoActiveOwner extends StatelessWidget {
  const _NoActiveOwner({super.key});

  @override
  Widget build(BuildContext context) {
    final color = context.palette.orange;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.warning_amber_rounded, size: 14, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            context.l10n.adminOrgNoActiveOwner,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

/// Looks and behaves like the accounts table of the Users section.
class _OrganizationsTable extends StatelessWidget {
  const _OrganizationsTable({
    required this.organizations,
    required this.openId,
    required this.onOpen,
  });

  final List<_Organization> organizations;
  final String? openId;
  final ValueChanged<_Organization> onOpen;

  /// Below this the columns do not fit: each row becomes a block of lines.
  static const double _compactBelow = 700;
  static const double _countWidth = 82;
  static const double _createdWidth = 132;
  static const double _chevronWidth = 22;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: palette.muted,
    );
    Widget label(String text, {TextAlign? align}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: head,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _compactBelow;
        return Container(
          key: const ValueKey('admin_orgs_table'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: palette.blockFill(SurfaceScope.depthOf(context) + 1),
            borderRadius: BorderRadius.circular(
              SurfaceScope.concentric(
                context,
                fallback: AppDensity.of(context).radiusLg,
                floor: AppDensity.of(context).radiusMd,
              ),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact)
                  Container(
                    key: const ValueKey('admin_orgs_table_header'),
                    color: palette.surfaceSoft,
                    padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                    child: Row(
                      children: [
                        Expanded(child: label(l10n.adminOrgName)),
                        const SizedBox(width: 12),
                        Expanded(child: label(l10n.adminOrgOwners)),
                        for (final column in [
                          l10n.cloudAccessMembers,
                          l10n.cloudAccessTeams,
                          l10n.adminOrgVaults,
                        ])
                          SizedBox(
                            width: _countWidth,
                            child: label(column, align: TextAlign.end),
                          ),
                        const SizedBox(width: 18),
                        SizedBox(
                          width: _createdWidth,
                          child: label(l10n.adminUsersColumnCreated),
                        ),
                        const SizedBox(width: _chevronWidth),
                      ],
                    ),
                  ),
                for (final (index, organization) in organizations.indexed) ...[
                  if (index > 0) const Divider(height: 1, thickness: 1),
                  _row(context, organization, compact),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _row(BuildContext context, _Organization org, bool compact) {
    final l10n = context.l10n;
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    final name = Text(
      org.name,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );
    final owners = org.ownerNames.isEmpty
        ? null
        : Text(
            org.ownerNames.join(', '),
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          );
    final warning = org.activeOwnerCount == 0
        ? _NoActiveOwner(key: ValueKey('admin_org_no_owner_${org.id}'))
        : null;
    final chevron = SizedBox(
      width: _chevronWidth,
      child: Icon(Icons.chevron_right_rounded, size: 18, color: palette.muted),
    );
    return MergeSemantics(
      key: ValueKey('admin_org_${org.id}'),
      child: InkWell(
        onTap: () => onOpen(org),
        child: Container(
          color: org.id == openId ? palette.lime.withValues(alpha: .14) : null,
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(
            children: compact
                ? [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          if (owners != null) ...[
                            const SizedBox(height: 3),
                            owners,
                          ],
                          if (warning != null) ...[
                            const SizedBox(height: 3),
                            warning,
                          ],
                          const SizedBox(height: 5),
                          Text(
                            '${l10n.cloudAccessMembers} '
                            '${_count(org.memberCount)} · '
                            '${l10n.cloudAccessTeams} '
                            '${_count(org.teamCount)} · '
                            '${l10n.adminOrgVaults} '
                            '${_count(org.vaultCount)}',
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                    chevron,
                  ]
                : [
                    Expanded(child: name),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [?owners, ?warning],
                      ),
                    ),
                    for (final value in [
                      org.memberCount,
                      org.teamCount,
                      org.vaultCount,
                    ])
                      SizedBox(
                        width: _countWidth,
                        child: Text(
                          _count(value),
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    const SizedBox(width: 18),
                    SizedBox(
                      width: _createdWidth,
                      child: Text(
                        adminDate(context, org.createdAt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    ),
                    chevron,
                  ],
          ),
        ),
      ),
    );
  }
}

/// One organization in a panel over the right edge of the console. It closes
/// itself when the console or the account and server it was opened for go.
class _OrganizationDrawer extends StatefulWidget {
  const _OrganizationDrawer({
    required this.app,
    required this.orgId,
    required this.onChanged,
  });

  final AppController app;
  final String orgId;
  final VoidCallback onChanged;

  @override
  State<_OrganizationDrawer> createState() => _OrganizationDrawerState();
}

class _OrganizationDrawerState extends State<_OrganizationDrawer> {
  late final _Scope _scope = _Scope(widget.app);
  ModalRoute<Object?>? _route;
  late final AdminReauth _reauth = AdminReauth(widget.app);
  _Detail? _detail;
  Object? _loadError;
  Object? _actionError;
  String? _joinLink;
  String? _added;
  String? _initialTeamId;
  bool _adding = false;
  int _tab = 0;
  bool _loading = false;
  bool _busy = false;
  int _request = 0;

  AppController get app => widget.app;

  bool get _live =>
      mounted &&
      (_route?.isActive ?? true) &&
      _scope.current &&
      app.stage == ClientStage.workspace &&
      !app.workspaceLocked &&
      app.page == WorkspacePage.admin;

  @override
  void initState() {
    super.initState();
    // Captured now, not at first use: it names what the panel was opened for.
    _scope;
    app.addListener(_onAppChanged);
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _reauth.forget();
    app.removeListener(_onAppChanged);
    super.dispose();
  }

  void _onAppChanged() {
    if (!mounted) return;
    if (_live) {
      if (_adding && !_canAdd) setState(() => _adding = false);
      return;
    }
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    // A confirmation or the password dialog over this panel goes with it.
    navigator.popUntil((other) => other == route);
    navigator.removeRoute(route);
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    _Detail? detail;
    Object? error;
    try {
      detail = _Detail(
        await CloudAccessService(app).api.adminOrganization(widget.orgId),
      );
    } catch (caught) {
      error = caught;
    }
    if (!_live || request != _request) return;
    setState(() {
      _loading = false;
      _loadError = error;
      if (detail != null) _detail = detail;
    });
  }

  Future<void> _makeOwner({
    required String userId,
    required String title,
    required String action,
  }) async {
    if (_busy) return;
    final confirmed = await confirmCloudAction(
      context,
      title: title,
      message: context.l10n.adminOrgOwnerConfirm,
      action: action,
      destructive: false,
    );
    if (!confirmed || !mounted || !_live || _busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
      _added = null;
    });
    Object? error;
    var cancelled = false;
    try {
      cancelled = !await _reauth.run(context, (verifier) async {
        await CloudAccessService(app).api.adminSetOrganizationOwner(
          widget.orgId,
          userId,
          loginVerifier: verifier,
        );
      });
    } catch (caught) {
      error = caught;
    }
    if (!_live) return;
    if (cancelled) {
      setState(() => _busy = false);
      return;
    }
    setState(() => _actionError = error);
    // Also after a refusal: the members shown are what it disagreed with.
    widget.onChanged();
    await _load();
    if (_live) setState(() => _busy = false);
  }

  Future<void> _invite(_Detail detail) async {
    if (_busy) return;
    final l10n = context.l10n;
    final username = TextEditingController();
    var role = 'member';
    String? teamId;
    final accepted = await showAppDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: Text(l10n.cloudAccessInviteMember),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('admin_org_invite_username'),
                controller: username,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: l10n.cloudAccessInviteUsername,
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: role,
                isExpanded: true,
                decoration: InputDecoration(labelText: l10n.cloudAccessRole),
                items: [
                  DropdownMenuItem(
                    value: 'member',
                    child: Text(l10n.cloudAccessOrgRoleMember),
                  ),
                  if (detail.supportsRoles)
                    DropdownMenuItem(
                      value: 'editor',
                      child: Text(l10n.orgMemberEditor),
                    ),
                  DropdownMenuItem(
                    value: 'admin',
                    child: Text(l10n.cloudAccessOrgRoleAdmin),
                  ),
                ],
                onChanged: (value) => update(() => role = value ?? 'member'),
              ),
              if (detail.teams.isNotEmpty) ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  initialValue: teamId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.cloudAccessInitialTeam,
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                      value: null,
                      child: Text(l10n.cloudAccessNoTeam),
                    ),
                    for (final team in detail.teams)
                      DropdownMenuItem<String?>(
                        value: team.id,
                        child: Text(team.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => update(() => teamId = value),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cloudAccessCancel),
            ),
            FilledButton(
              key: const ValueKey('admin_org_invite_create'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.cloudAccessCreateInvitation),
            ),
          ],
        ),
      ),
    );
    final name = username.text.trim();
    // The dialog route may still be finishing its closing animation.
    if (accepted != true || !mounted || !_live || _busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
      _added = null;
    });
    try {
      Map<String, dynamic>? created;
      final done = await _reauth.run(context, (verifier) async {
        created = await CloudAccessService(app).api
            .adminCreateOrganizationInvitation(
              widget.orgId,
              role: role,
              username: name.isEmpty ? null : name,
              teamId: teamId,
              loginVerifier: verifier,
            );
      });
      if (!_live) return;
      if (done && created != null) {
        final origin = Uri.parse(app.api!.baseUrl);
        final base = Uri(
          scheme: origin.scheme,
          host: origin.host,
          port: origin.hasPort ? origin.port : null,
        );
        setState(
          () => _joinLink =
              '$base/join#$orgJoinFragmentPrefix${created!['token']}',
        );
      }
    } catch (error) {
      if (_live) setState(() => _actionError = error);
    } finally {
      if (_live) setState(() => _busy = false);
    }
  }

  String _errorText(Object error) => switch (error) {
    ApiException(code: 'ORG_MEMBER_REQUIRED') =>
      context.l10n.adminOrgMemberRequired,
    ApiException(code: 'ORG_LIMIT' || 'ORG_MEMBER_LIMIT') =>
      context.l10n.adminOrgAddLimit,
    ApiException(statusCode: 404) => context.l10n.adminOrgAddMissing,
    _ => adminErrorText(context, error),
  };

  bool get _canAdd =>
      app.canInstance(InstanceCapability.organizationsWrite) &&
      app.canInstance(InstanceCapability.accountsRead) &&
      (app.instance?.capabilities.contains('admin_org_members_v1') ?? false);

  void _pick([String? teamId]) {
    setState(() {
      _adding = true;
      _initialTeamId = teamId;
      _actionError = null;
      _added = null;
    });
  }

  Future<void> _add(
    AdminAccountMetadata account,
    List<String> teamIds,
    String? role,
  ) => _saveMember(account.userId, account.username, teamIds, role: role);

  Future<void> _saveMember(
    String userId,
    String username,
    List<String> teamIds, {
    String? role,
    String? expectedRole,
  }) async {
    if (!_live || !_canAdd || _busy) return;
    setState(() => _busy = true);
    try {
      final done = await _reauth.run(context, (verifier) async {
        if (!_live || !_canAdd) return;
        await CloudAccessService(app).api.adminAddOrganizationMember(
          widget.orgId,
          userId,
          teamIds: teamIds,
          role: role,
          expectedRole: expectedRole,
          loginVerifier: verifier,
        );
      });
      if (!done || !_live || !_canAdd) return;
      setState(() => _added = username);
    } catch (error) {
      if (!_live) return;
      setState(() => _actionError = error);
    } finally {
      if (_live) setState(() => _busy = false);
    }
    setState(() => _adding = false);
    widget.onChanged();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final density = AppDensity.of(context);
    final palette = context.palette;
    final l10n = context.l10n;
    final detail = _detail;
    final org = detail?.organization;
    final muted = TextStyle(color: palette.muted, fontSize: 12);
    final content = Column(
      key: ValueKey('admin_org_drawer_${widget.orgId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: palette.accentContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.apartment_rounded,
                color: palette.onAccentContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: org?.name ?? l10n.adminOrgDetailsTitle,
                    child: Text(
                      org?.name ?? l10n.adminOrgDetailsTitle,
                      key: const ValueKey('admin_org_drawer_name'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  if (org != null)
                    Text(
                      '${l10n.adminUsersColumnCreated} ${adminDate(context, org.createdAt, time: true)}',
                      style: muted,
                    ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('admin_org_drawer_close'),
              tooltip: l10n.close,
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_loading || _busy)
          const LinearProgressIndicator(minHeight: 2)
        else
          const Divider(height: 2),
        if (_adding && detail != null && _canAdd)
          Expanded(
            child: _MemberPicker(
              scope: _scope,
              detail: detail,
              initialTeamId: _initialTeamId,
              busy: _busy,
              onCancel: () => setState(() => _adding = false),
              onAdd: _add,
            ),
          )
        else ...[
          if (_actionError != null || _loadError != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _errorText(_actionError ?? _loadError!),
                    style: TextStyle(color: palette.red),
                  ),
                ),
                if (_loadError != null)
                  TextButton(
                    key: const ValueKey('admin_org_drawer_retry'),
                    onPressed: _loading ? null : _load,
                    child: Text(l10n.retry),
                  ),
              ],
            ),
          if (_added case final username?)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 18,
                    color: palette.accentText,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.adminOrgAdded(username),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: muted,
                    ),
                  ),
                ],
              ),
            ),
          if (detail != null) ..._details(context, detail, muted),
        ],
      ],
    );
    // Keep the actions reachable in a short window or above a soft keyboard.
    final padded = LayoutBuilder(
      builder: (context, constraints) {
        final child = Padding(padding: density.dialogPadding, child: content);
        final minHeight = _adding ? 360.0 : 520.0;
        if (constraints.maxHeight >= minHeight) return child;
        return SingleChildScrollView(
          child: SizedBox(height: minHeight, child: child),
        );
      },
    );
    if (isIosPhone(context)) return SafeArea(child: padded);
    return Dialog(
      insetPadding: EdgeInsets.zero,
      alignment: Alignment.centerRight,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(
          left: Radius.circular(
            MediaQuery.sizeOf(context).width > density.dialogLg
                ? density.radiusLg
                : 0,
          ),
        ),
      ),
      child: SizedBox(
        width: density.dialogLg,
        height: double.infinity,
        child: padded,
      ),
    );
  }

  List<Widget> _details(BuildContext context, _Detail detail, TextStyle muted) {
    final l10n = context.l10n;
    final org = detail.organization;
    final selfIsOwner = detail.members.any(
      (member) =>
          member.role == 'owner' && app.isCurrentAdminAccount(member.userId),
    );
    final enabled = !_busy && !_loading;
    final canWrite = app.canInstance(InstanceCapability.organizationsWrite);
    final canInvite =
        canWrite &&
        (app.instance?.capabilities.contains('admin_org_invitations_v1') ??
            false);
    final tabs = [
      (l10n.cloudAccessMembers, detail.members.length),
      (l10n.cloudAccessTeams, detail.teams.length),
      (l10n.adminOrgVaults, detail.vaults.length),
    ];
    return [
      if (org.activeOwnerCount == 0) ...[
        const SizedBox(height: 10),
        const _NoActiveOwner(),
      ],
      if (_canAdd || canInvite) ...[
        const SizedBox(height: 14),
        SettingsActions(
          children: [
            if (_canAdd)
              FilledButton.icon(
                key: const ValueKey('admin_org_add'),
                onPressed: enabled ? () => _pick() : null,
                icon: const Icon(Icons.person_add_alt_rounded, size: 18),
                label: Text(l10n.adminOrgAddMember),
              ),
            if (canInvite)
              OutlinedButton.icon(
                key: const ValueKey('admin_org_invite'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.text,
                ),
                onPressed: enabled ? () => _invite(detail) : null,
                icon: const Icon(Icons.link_rounded, size: 18),
                label: Text(l10n.cloudAccessInviteMember),
              ),
          ],
        ),
      ],
      if (_joinLink != null) ...[
        const SizedBox(height: 10),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            FilledButton.tonalIcon(
              key: const ValueKey('admin_org_invite_copy'),
              onPressed: () {
                SensitiveClipboard.markSecret(_joinLink!);
                unawaited(Clipboard.setData(ClipboardData(text: _joinLink!)));
              },
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(l10n.cloudAccessCopyInvitation),
            ),
            Text(l10n.cloudAccessShownOnce, style: muted),
          ],
        ),
      ],
      const SizedBox(height: 14),
      SettingsSegments<int>(
        value: _tab,
        onChanged: (index) => setState(() => _tab = index),
        options: [
          for (final (index, tab) in tabs.indexed)
            (
              value: index,
              key: ValueKey('admin_org_tab_$index'),
              label: '${tab.$1}  ${_count(tab.$2)}',
              icon: null,
            ),
        ],
      ),
      const SizedBox(height: 6),
      Expanded(
        child: tabs[_tab].$2 == 0
            ? Center(child: Text(l10n.adminOrgNone, style: muted))
            : ListView.separated(
                key: ValueKey('admin_org_list_$_tab'),
                itemCount: tabs[_tab].$2,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  if (_tab == 0) {
                    return _memberRow(
                      context,
                      detail,
                      detail.members[index],
                      enabled,
                    );
                  }
                  if (_tab == 1) {
                    final team = detail.teams[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.groups_outlined),
                      title: Text(team.name),
                      subtitle: Text(
                        l10n.offboardMemberCount(team.memberCount),
                        style: muted,
                      ),
                      trailing: _canAdd
                          ? IconButton(
                              key: ValueKey('admin_org_team_add_${team.id}'),
                              tooltip: l10n.adminOrgAddMember,
                              onPressed: enabled ? () => _pick(team.id) : null,
                              icon: const Icon(Icons.person_add_alt_rounded),
                            )
                          : null,
                    );
                  }
                  final vault = detail.vaults[index];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.lock_outline_rounded),
                    title: Text(
                      l10n.adminOrgVaultId(
                        vault.id.length > 8
                            ? vault.id.substring(0, 8)
                            : vault.id,
                      ),
                    ),
                    subtitle: Text(
                      l10n.adminOrgVaultOwner(vault.ownerName),
                      style: muted,
                    ),
                  );
                },
              ),
      ),
      if (canWrite && !selfIsOwner) ...[
        const Divider(height: 12),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            key: const ValueKey('admin_org_take_over'),
            onPressed: !enabled || app.currentAccountId == null
                ? null
                : () => _makeOwner(
                    userId: app.currentAccountId!,
                    title: l10n.adminOrgTakeOverTitle(org.name),
                    action: l10n.adminOrgTakeOver,
                  ),
            icon: const Icon(Icons.admin_panel_settings_outlined, size: 17),
            label: Text(l10n.adminOrgTakeOver),
          ),
        ),
      ],
    ];
  }

  Widget _memberRow(
    BuildContext context,
    _Detail detail,
    _Member member,
    bool enabled,
  ) {
    final l10n = context.l10n;
    final palette = context.palette;
    final role = switch (member.role) {
      'owner' => l10n.cloudAccessOrgRoleOwner,
      'admin' => l10n.cloudAccessOrgRoleAdmin,
      'member' => l10n.cloudAccessOrgRoleMember,
      'editor' => l10n.orgMemberEditor,
      _ => member.role,
    };
    final status = switch (member.status) {
      'active' => l10n.adminPanelAccountStatusActive,
      'disabled' => l10n.adminPanelAccountStatusDisabled,
      'deleting' => l10n.adminPanelAccountStatusDeleting,
      _ => member.status,
    };
    final teams = detail.teams
        .where((t) => member.teamIds.contains(t.id))
        .map((t) => t.name)
        .join(' · ');
    return CloudRow(
      key: ValueKey('admin_org_member_${member.userId}'),
      icon: CircleAvatar(
        radius: 18,
        backgroundColor: member.role == 'owner'
            ? palette.accentContainer
            : palette.fill,
        foregroundColor: member.role == 'owner'
            ? palette.onAccentContainer
            : palette.text,
        child: Text(
          member.username.characters.take(1).toString().toUpperCase(),
        ),
      ),
      title: Text(
        member.username,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$role · $status',
            style: TextStyle(
              fontSize: 12,
              color: member.status == 'active' ? palette.muted : palette.orange,
            ),
          ),
          if (teams.isNotEmpty)
            Text(
              teams,
              style: TextStyle(fontSize: 12, color: palette.accentText),
            ),
        ],
      ),
      actions: [
        if (detail.supportsRoles &&
            _canAdd &&
            member.status == 'active' &&
            member.role != 'owner' &&
            !app.isCurrentAdminAccount(member.userId))
          PopupMenuButton<String>(
            key: ValueKey('admin_org_role_${member.userId}'),
            tooltip: l10n.orgMemberLevel,
            enabled: enabled,
            initialValue: member.role,
            onSelected: (value) {
              if (value != member.role) {
                unawaited(
                  _saveMember(
                    member.userId,
                    member.username,
                    const [],
                    role: value,
                    expectedRole: member.role,
                  ),
                );
              }
            },
            itemBuilder: (_) => [
              for (final choice in _roleChoices(l10n).entries)
                appCheckedMenuItem(
                  context,
                  value: choice.key,
                  checked: choice.key == member.role,
                  child: Text(choice.value),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.orgMemberLevel,
                    style: TextStyle(color: palette.accentText, fontSize: 13),
                  ),
                  const Icon(Icons.expand_more_rounded, size: 16),
                ],
              ),
            ),
          ),
        if (app.canInstance(InstanceCapability.organizationsWrite) &&
            member.status == 'active' &&
            member.role != 'owner' &&
            !app.isCurrentAdminAccount(member.userId))
          TextButton(
            key: ValueKey('admin_org_make_owner_${member.userId}'),
            onPressed: !enabled
                ? null
                : () => _makeOwner(
                    userId: member.userId,
                    title: l10n.adminOrgMakeOwnerTitle(member.username),
                    action: l10n.adminOrgMakeOwner,
                  ),
            child: Text(l10n.adminOrgMakeOwner),
          ),
      ],
    );
  }
}
