import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../auth/password_reset.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_account_names.dart';
import 'admin_facts.dart';
import 'admin_invitations.dart';
import 'admin_panel.dart';
import 'admin_password_reset.dart';
import 'admin_reauth.dart';
import 'admin_roles.dart';
import 'admin_table.dart';
import 'app_density.dart';
import 'app_motion.dart';
import 'app_notice.dart';
import 'app_theme.dart';
import 'credential_visibility/credential_visibility_admin_ui.dart';
import 'ios_native/ios_mode.dart';
import 'page_kit.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';
import 'surfaces.dart';
import 'workspace_details.dart';
import 'workspace_widgets.dart';

AdminPanelSection adminAccountsSection() => AdminPanelSection(
  id: 'users',
  icon: Icons.manage_accounts_outlined,
  title: (l10n) => l10n.adminPanelUsersTitle,
  wide: true,
  available: (app) => app.canInstance(InstanceCapability.accountsRead),
  onFirstShown: (app) {
    if (app.adminAccountsPage == null && !app.adminAccountsLoading) {
      unawaited(app.loadAdminAccounts());
    }
    if (app.adminAccountInvitationsPage == null &&
        !app.adminAccountInvitationsLoading) {
      unawaited(app.loadAdminAccountInvitations(offset: 0));
    }
  },
  builder: (_, app) => _AdminUsersSection(app: app),
);

class _AdminAccountsCard extends StatefulWidget {
  const _AdminAccountsCard({required this.app});

  final AppController app;

  @override
  State<_AdminAccountsCard> createState() => _AdminAccountsCardState();
}

class _AdminAccountsCardState extends State<_AdminAccountsCard> {
  final _filter = TextEditingController();

  /// The account whose details are open beside the table, if any.
  String? _openUserId;

  AppController get app => widget.app;

  /// Opens the account's details in a panel floating over the right edge of
  /// the console. The table stays where it is behind it.
  Future<void> _openAccount(AdminAccountMetadata account) async {
    if (_openUserId != null) return;
    final userId = account.userId;
    setState(() => _openUserId = userId);
    await showAppDialog<void>(
      context: context,
      motion: AppDialogMotion.sideSheet,
      builder: (_) => _AdminAccountDrawer(app: app, userId: userId),
    );
    // Gone with the console (signed out, locked, no longer an administrator):
    // the controller has dropped what the panel had loaded already.
    if (!mounted) return;
    // What the panel expanded belongs to it: closing it folds them again.
    if (app.adminAccountSessionsUserId == userId) {
      unawaited(app.toggleAdminAccountSessions(userId: userId));
    }
    setState(() => _openUserId = null);
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  /// Narrows the loaded page only; the server pages the full list.
  List<AdminAccountMetadata> _visible(List<AdminAccountMetadata> accounts) {
    final query = _filter.text.trim().toLowerCase();
    if (query.isEmpty) return accounts;
    return [
      for (final account in accounts)
        if (account.username.toLowerCase().contains(query) ||
            (account.email?.toLowerCase().contains(query) ?? false) ||
            account.userId.contains(query))
          account,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final page = app.adminAccountsPage;
    final first = page == null || page.accounts.isEmpty ? 0 : page.offset + 1;
    final last = page == null ? 0 : page.offset + page.accounts.length;
    return AdminCard(
      title: context.l10n.instanceAccountsAndSessions,
      primary: !app.canInstance(InstanceCapability.accountsWrite)
          ? null
          : FilledButton.icon(
              key: const ValueKey('admin_accounts_invite'),
              onPressed:
                  app.adminAccountInvitationSubmitting ||
                      app.adminAccountInvitationBusyId != null
                  ? null
                  : () => unawaited(issueAdminInvitation(context, app)),
              icon: const Icon(Icons.person_add_alt_1_rounded),
              label: Text(context.l10n.adminInvite),
            ),
      actions: [
        IconButton(
          tooltip: page == null
              ? context.l10n.loadAdminAccounts
              : context.l10n.refreshAdminAccounts,
          onPressed:
              app.adminAccountsLoading || app.adminAccountActionBusyId != null
              ? null
              : () =>
                    unawaited(app.loadAdminAccounts(offset: page?.offset ?? 0)),
          icon: app.adminAccountsLoading
              ? const SizedBox(
                  width: 17,
                  height: 17,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded),
        ),
      ],
      children: [
        if (app.adminAccountsError case final error?) ...[
          const SizedBox(height: 12),
          Semantics(
            label: context.l10n.couldntLoadTheAdminAccountList,
            child: Text(
              context.l10n.couldntLoadTheAccountListError(error),
              style: TextStyle(color: context.palette.red),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed:
                app.adminAccountsLoading || app.adminAccountActionBusyId != null
                ? null
                : () => unawaited(
                    app.loadAdminAccounts(offset: page?.offset ?? 0),
                  ),
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text(context.l10n.retryAccountList),
          ),
        ],
        // While an account's panel is open the outcome of its actions is
        // reported there, not behind it.
        if (_openUserId == null) _AdminAccountActionOutcome(app: app),
        if (app.adminAccountsLoading && page == null) ...[
          const SizedBox(height: 14),
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(context.l10n.readingAdminAccountList),
        ] else if (page case final value?) ...[
          const SizedBox(height: 12),
          Text(
            value.total == 0
                ? context.l10n.noAccountsFound
                : context.l10n.showingFirstLastOfAdmincountAccounts(
                    first,
                    last,
                    adminCount(value.total),
                  ),
            style: TextStyle(color: context.palette.muted, fontSize: 12),
          ),
          if (value.accounts.isEmpty && value.total > 0)
            Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Text(context.l10n.noAccountsOnThisPage),
            ),
          // The filter text outlives a page change, so the field stays as
          // long as it holds text: a one-account page must not hide the
          // only control that can clear it.
          if (value.accounts.length > 1 || _filter.text.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            TextField(
              textAlignVertical: TextAlignVertical.center,
              key: const ValueKey('admin_accounts_filter'),
              controller: _filter,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded, size: 18),
                hintText: context.l10n.adminPanelUserFilterHint,
              ),
            ),
          ],
          if (value.accounts.isNotEmpty && _visible(value.accounts).isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Text(
                context.l10n.adminPanelUserFilterNoMatch,
                style: TextStyle(color: context.palette.muted, fontSize: 12),
              ),
            ),
          if (_visible(value.accounts).isNotEmpty) ...[
            const SizedBox(height: 12),
            _AdminAccountsTable(
              app: app,
              accounts: _visible(value.accounts),
              openUserId: _openUserId,
              onOpen: (account) => unawaited(_openAccount(account)),
            ),
          ],
          AdminPager(
            hasPrevious: value.hasPrevious,
            hasNext: value.hasNext,
            onPrevious:
                app.adminAccountsLoading || app.adminAccountActionBusyId != null
                ? null
                : () => unawaited(app.previousAdminAccountsPage()),
            onNext:
                app.adminAccountsLoading || app.adminAccountActionBusyId != null
                ? null
                : () => unawaited(app.nextAdminAccountsPage()),
          ),
        ],
      ],
    );
  }
}

/// The panel chosen in the users section: accounts, or invitations.
class _AdminUsersSection extends StatefulWidget {
  const _AdminUsersSection({required this.app});

  final AppController app;

  @override
  State<_AdminUsersSection> createState() => _AdminUsersSectionState();
}

class _AdminUsersSectionState extends State<_AdminUsersSection> {
  var _invitations = false;

  @override
  Widget build(BuildContext context) => SettingsCards(
    children: [
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox(
          width: 320,
          child: SettingsSegments<bool>(
            key: const ValueKey('admin_users_tabs'),
            value: _invitations,
            options: [
              (
                value: false,
                key: const ValueKey('admin_users_accounts'),
                label: context.l10n.accounts,
                icon: Icons.people_outline_rounded,
              ),
              (
                value: true,
                key: const ValueKey('admin_users_invitations'),
                label: context.l10n.cloudAccessInvitations,
                icon: Icons.mail_outline_rounded,
              ),
            ],
            onChanged: (value) => setState(() => _invitations = value),
          ),
        ),
      ),
      if (_invitations)
        AdminAccountInvitationsCard(app: widget.app)
      else
        _AdminAccountsCard(app: widget.app),
    ],
  );
}

/// What the last action on an account did: its error, or its notice.
class _AdminAccountActionOutcome extends StatelessWidget {
  const _AdminAccountActionOutcome({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (app.adminAccountActionError case final error?) ...[
        const SizedBox(height: 12),
        Semantics(
          label: context.l10n.adminAccountActionFailed,
          child: Text(
            context.l10n.accountActionFailedError(error),
            style: TextStyle(color: context.palette.red),
          ),
        ),
      ],
      if (app.adminAccountActionNotice case final notice?) ...[
        const SizedBox(height: 12),
        Text(notice, style: TextStyle(color: context.palette.lime)),
      ],
    ],
  );
}

/// The accounts of the page as a table: one row per account, the columns an
/// administrator scans for. Everything else about an account, and every
/// action on it, is in the panel a row opens ([_AdminAccountDrawer]).
class _AdminAccountsTable extends StatelessWidget {
  const _AdminAccountsTable({
    required this.app,
    required this.accounts,
    required this.openUserId,
    required this.onOpen,
  });

  final AppController app;
  final List<AdminAccountMetadata> accounts;
  final String? openUserId;
  final ValueChanged<AdminAccountMetadata> onOpen;

  /// Below this the count and date columns do not fit beside the name: each
  /// row becomes two lines.
  static const double _compactBelow = 620;

  static const double _statusWidth = 118;
  static const double _countWidth = 82;
  static const double _createdWidth = 132;
  static const double _chevronWidth = 22;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _compactBelow;
        TextStyle head() => TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: palette.muted,
        );
        return Container(
          key: const ValueKey('admin_accounts_table'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: workspaceBlockFill(context),
            borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact)
                  Container(
                    key: const ValueKey('admin_accounts_table_header'),
                    color: palette.surfaceSoft,
                    padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            context.l10n.adminUsersColumnUser,
                            style: head(),
                          ),
                        ),
                        SizedBox(
                          width: _statusWidth,
                          child: Text(
                            context.l10n.adminUsersColumnStatus,
                            style: head(),
                          ),
                        ),
                        SizedBox(
                          width: _countWidth,
                          child: Text(
                            context.l10n.adminUsersColumnDevices,
                            textAlign: TextAlign.end,
                            style: head(),
                          ),
                        ),
                        SizedBox(
                          width: _countWidth,
                          child: Text(
                            context.l10n.adminUsersColumnSessions,
                            textAlign: TextAlign.end,
                            style: head(),
                          ),
                        ),
                        const SizedBox(width: 18),
                        SizedBox(
                          width: _createdWidth,
                          child: Text(
                            context.l10n.adminUsersColumnCreated,
                            style: head(),
                          ),
                        ),
                        const SizedBox(width: _chevronWidth),
                      ],
                    ),
                  ),
                for (final (index, account) in accounts.indexed) ...[
                  // The header is a band of its own; rows keep a soft
                  // separator between them.
                  if (index > 0) const Divider(height: 1, thickness: 1),
                  _AdminAccountRow(
                    key: ValueKey('admin_account_${account.userId}'),
                    account: account,
                    isCurrentAccount: app.isCurrentAdminAccount(account.userId),
                    open: account.userId == openUserId,
                    compact: compact,
                    onTap: () => onOpen(account),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AdminAccountRow extends StatelessWidget {
  const _AdminAccountRow({
    required this.account,
    required this.isCurrentAccount,
    required this.open,
    required this.compact,
    required this.onTap,
    super.key,
  });

  final AdminAccountMetadata account;
  final bool isCurrentAccount;
  final bool open;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    final name = adminNamesCell(
      context,
      Row(
        children: [
          Flexible(
            child: Text(
              account.username,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          // The only administrator the account list can identify is the
          // signed-in one; the server does not report the flag per account.
          if (isCurrentAccount) ...[
            const SizedBox(width: 8),
            KeyedSubtree(
              key: const ValueKey('admin_account_self_chip'),
              child: WorkspacePill(label: context.l10n.adminPanelAccountYou),
            ),
          ],
        ],
      ),
      adminSecondaryEmail(account.username, account.email),
    );
    final status = Align(
      alignment: Alignment.centerLeft,
      child: AdminStatusPill(
        key: ValueKey('admin_account_status_${account.userId}'),
        status: account.status,
      ),
    );
    final chevron = Icon(
      Icons.chevron_right_rounded,
      size: 18,
      color: palette.muted,
    );
    // One node for the whole row: a button named after the account, as
    // assistive technology and browser automation expect of a table row that
    // opens something.
    return MergeSemantics(
      child: InkWell(
        onTap: onTap,
        child: Container(
          color: open ? palette.lime.withValues(alpha: .14) : null,
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: compact
              ? Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          const SizedBox(height: 5),
                          Text(
                            '${context.l10n.adminUsersColumnDevices} '
                            '${adminCount(account.activeDeviceCount)} · '
                            '${context.l10n.adminUsersColumnSessions} '
                            '${adminCount(account.activeSessionCount)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    status,
                    SizedBox(
                      width: _AdminAccountsTable._chevronWidth,
                      child: chevron,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: name),
                    SizedBox(
                      width: _AdminAccountsTable._statusWidth,
                      child: status,
                    ),
                    SizedBox(
                      width: _AdminAccountsTable._countWidth,
                      child: Text(
                        adminCount(account.activeDeviceCount),
                        textAlign: TextAlign.end,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    SizedBox(
                      width: _AdminAccountsTable._countWidth,
                      child: Text(
                        adminCount(account.activeSessionCount),
                        textAlign: TextAlign.end,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    const SizedBox(width: 18),
                    SizedBox(
                      width: _AdminAccountsTable._createdWidth,
                      child: Text(
                        adminDate(context, account.createdAt),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: muted,
                      ),
                    ),
                    SizedBox(
                      width: _AdminAccountsTable._chevronWidth,
                      child: chevron,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// One account's details and actions, in a panel that floats over the right
/// edge of the console while the accounts table stays behind it.
///
/// It reads the account from the loaded page every time the controller
/// changes, so a status change or a reload shows at once, and it closes
/// itself when the console it belongs to is no longer on screen.
class _AdminAccountDrawer extends StatefulWidget {
  const _AdminAccountDrawer({required this.app, required this.userId});

  final AppController app;
  final String userId;

  @override
  State<_AdminAccountDrawer> createState() => _AdminAccountDrawerState();
}

class _AdminAccountDrawerState extends State<_AdminAccountDrawer> {
  AppController get app => widget.app;
  ModalRoute<Object?>? _route;
  late final AdminReauth _reauth = AdminReauth(widget.app);

  /// This account's instance role, on a server that has them. Until it is
  /// known an admin is offered no action on the account.
  InstanceRoleEntry? _roleEntry;
  bool _rolesKnown = false;
  bool _roleBusy = false;
  Object? _roleError;
  int _roleRequest = 0;

  bool get _consoleOpen =>
      app.stage == ClientStage.workspace &&
      !app.workspaceLocked &&
      app.canInstance(InstanceCapability.accountsRead) &&
      app.page == WorkspacePage.admin;

  @override
  void initState() {
    super.initState();
    app.addListener(_onAppChanged);
    if (app.instanceRolesAvailable) unawaited(_loadRole());
  }

  Future<void> _loadRole() async {
    final request = ++_roleRequest;
    try {
      final entry = (await loadInstanceRoles(app))
          .where((item) => item.userId == widget.userId)
          .firstOrNull;
      if (!mounted || request != _roleRequest) return;
      setState(() {
        _roleEntry = entry;
        _rolesKnown = true;
      });
    } catch (error) {
      if (!mounted || request != _roleRequest) return;
      setState(() => _roleError = error);
    }
  }

  Future<void> _changeRole(AdminAccountMetadata account, String? role) async {
    if (_roleBusy) return;
    setState(() {
      _roleBusy = true;
      _roleError = null;
    });
    try {
      await changeInstanceRole(
        context,
        app,
        _reauth,
        userId: account.userId,
        username: account.username,
        role: role,
      );
    } catch (error) {
      if (mounted) setState(() => _roleError = error);
    }
    if (!mounted) return;
    setState(() => _roleBusy = false);
    await _loadRole();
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
    if (!_consoleOpen) {
      final route = _route;
      if (route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
      return;
    }
    setState(() {});
  }

  AdminAccountMetadata? get _account {
    for (final account
        in app.adminAccountsPage?.accounts ?? const <AdminAccountMetadata>[]) {
      if (account.userId == widget.userId) return account;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final density = AppDensity.of(context);
    final title = Row(
      children: [
        Expanded(
          child: Text(
            context.l10n.adminUserDetailsTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        IconButton(
          key: const ValueKey('admin_account_drawer_close'),
          tooltip: context.l10n.close,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    );
    final body = account == null
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.l10n.adminUserNoLongerListed,
              style: TextStyle(color: context.palette.muted),
            ),
          )
        : _AdminAccountDetails(
            app: app,
            account: account,
            reauth: _reauth,
            isRoot:
                _roleEntry?.role == 'root' ||
                (app.isCurrentAdminAccount(account.userId) &&
                    app.isInstanceAdmin),
            actionsAllowed:
                !app.instanceRolesAvailable ||
                app.instanceAccess.isRoot ||
                (_rolesKnown && _roleEntry == null),
            roleArea: !app.instanceRolesAvailable
                ? null
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_roleError case final error?)
                        Text(
                          adminErrorText(context, error),
                          style: TextStyle(color: context.palette.red),
                        ),
                      if (_rolesKnown)
                        AdminAccountRoleArea(
                          app: app,
                          userId: account.userId,
                          username: account.username,
                          entry: _roleEntry,
                          busy: _roleBusy,
                          onChange: (role) =>
                              unawaited(_changeRole(account, role)),
                          onClosedOffboarding: () {
                            if (!mounted) return;
                            unawaited(
                              app.loadAdminAccounts(
                                offset: app.adminAccountsPage?.offset ?? 0,
                              ),
                            );
                          },
                        ),
                    ],
                  ),
          );
    final content = Column(
      key: ValueKey('admin_account_drawer_${widget.userId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        title,
        SizedBox(height: density.space4),
        Expanded(child: SingleChildScrollView(child: body)),
      ],
    );
    // iPhone: the route is a system sheet that brings its own surface.
    if (isIosPhone(context)) {
      return SafeArea(
        child: Padding(padding: density.dialogPadding, child: content),
      );
    }
    return Dialog(
      insetPadding: EdgeInsets.zero,
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: density.dialogLg,
        height: double.infinity,
        child: Padding(padding: density.dialogPadding, child: content),
      ),
    );
  }
}

/// The content of [_AdminAccountDrawer] for an account that is in the list.
class _AdminAccountDetails extends StatelessWidget {
  const _AdminAccountDetails({
    required this.app,
    required this.account,
    required this.reauth,
    required this.isRoot,
    required this.actionsAllowed,
    this.roleArea,
  });

  final AppController app;
  final AdminAccountMetadata account;
  final AdminReauth reauth;
  final bool isRoot;

  /// False for an account only a root administrator may change.
  final bool actionsAllowed;
  final Widget? roleArea;

  @override
  Widget build(BuildContext context) {
    final isCurrentAccount = app.isCurrentAdminAccount(account.userId);
    final isDeleting = account.status == 'deleting';
    final isBusy = app.adminAccountActionBusyId == account.userId;
    final expanded = app.adminAccountSessionsUserId == account.userId;
    final actionsEnabled =
        !isCurrentAccount &&
        !isDeleting &&
        app.adminAccountActionBusyId == null &&
        app.adminAccountSessionActionBusyId == null &&
        !app.adminAccountsLoading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                account.username,
                key: const ValueKey('admin_account_drawer_username'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 10),
            AdminStatusPill(
              key: ValueKey('admin_account_detail_status_${account.userId}'),
              status: account.status,
            ),
          ],
        ),
        if (isCurrentAccount)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Icon(
                  Icons.admin_panel_settings_outlined,
                  size: 15,
                  color: context.palette.lime,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${context.l10n.adminPanelAccountYou} · '
                    '${instanceRoleLabel(context.l10n, app.instanceAccess.role)}',
                    style: TextStyle(
                      color: context.palette.lime,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        _AdminAccountActionOutcome(app: app),
        const SizedBox(height: 10),
        if (app.accountEmailAvailable)
          DetailLine(
            label: context.l10n.accountEmailLabel,
            value: account.email ?? '—',
            mono: false,
          ),
        DetailLine(label: context.l10n.userId, value: account.userId),
        DetailLine(
          label: context.l10n.activeDevices,
          value: adminCount(account.activeDeviceCount),
        ),
        DetailLine(
          label: context.l10n.activeSessions,
          value: adminCount(account.activeSessionCount),
        ),
        DetailLine(
          label: context.l10n.createdAt,
          value: adminDate(context, account.createdAt, time: true),
        ),
        if (app.accountEmailAvailable &&
            app.canInstance(InstanceCapability.accountsWrite) &&
            actionsAllowed &&
            !isDeleting)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: OutlinedButton.icon(
              key: const ValueKey('admin_account_edit_names'),
              onPressed:
                  app.adminAccountsLoading ||
                      app.adminAccountActionBusyId != null
                  ? null
                  : () => unawaited(
                      editAdminAccountNames(
                        context,
                        app,
                        reauth,
                        account,
                        usernameFixed: isRoot,
                      ),
                    ),
              icon: const Icon(Icons.edit_outlined),
              label: Text(context.l10n.adminEditAccountNames),
            ),
          ),
        ?roleArea,
        // credential-visibility: mode, escrow status, view credentials.
        if (app.isInstanceAdmin)
          CredentialVisibilityAdminAccountRow(app: app, account: account),
        if (isCurrentAccount)
          Text(
            context.l10n.currentSignedInAccountAdministrativeActions,
            style: TextStyle(color: context.palette.muted, fontSize: 11),
          )
        else if (isDeleting)
          Text(
            context.l10n.deletingAccountAdministrativeActionsUnavailable,
            style: TextStyle(color: context.palette.muted, fontSize: 11),
          )
        else ...[
          const SizedBox(height: 6),
          if (actionsAllowed &&
              app.canInstance(InstanceCapability.accountsWrite))
            SettingsActions(
              children: [
                OutlinedButton.icon(
                  onPressed: !actionsEnabled
                      ? null
                      : () => unawaited(
                          _confirmAdminAccountStatus(
                            context,
                            app,
                            account,
                            account.status == 'active' ? 'disabled' : 'active',
                            reauth,
                          ),
                        ),
                  icon: isBusy
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          account.status == 'active'
                              ? Icons.block_outlined
                              : Icons.check_circle_outline,
                        ),
                  label: Text(
                    account.status == 'active'
                        ? context.l10n.disableAccount
                        : context.l10n.adminPanelReEnableAccount,
                  ),
                ),
                if (!isRoot &&
                    account.status == 'active' &&
                    app.instanceRolesAvailable &&
                    (app.instance!.capabilities.contains(passwordResetCapability) ||
                        app.instance!.capabilities.contains(directPasswordCapability)))
                  OutlinedButton.icon(
                    key: const ValueKey('admin_account_reset_password'),
                    onPressed: !actionsEnabled
                        ? null
                        : () => unawaited(
                            showAdminPasswordReset(context, app, account),
                          ),
                    icon: const Icon(Icons.lock_reset_rounded),
                    label: Text(context.l10n.resetPassword),
                  ),
                OutlinedButton.icon(
                  onPressed: !actionsEnabled
                      ? null
                      : () => unawaited(
                          _confirmAdminAccountSessionRevocation(
                            context,
                            app,
                            account,
                            reauth,
                          ),
                        ),
                  icon: const Icon(Icons.logout_rounded),
                  label: Text(context.l10n.revokeAllSessions),
                ),
              ],
            ),
          SettingsLink(
            onTap:
                app.adminAccountActionBusyId != null || app.adminAccountsLoading
                ? null
                : () => unawaited(
                    app.toggleAdminAccountSessions(userId: account.userId),
                  ),
            icon: Icons.devices_other_rounded,
            expanded: expanded,
            label: expanded
                ? context.l10n.hideSessions
                : context.l10n.viewSessions,
          ),
        ],
        if (expanded && !isCurrentAccount && !isDeleting)
          _AdminAccountSessionsPanel(
            app: app,
            account: account,
            actionsAllowed: actionsAllowed,
          ),
      ],
    );
  }
}

class _AdminAccountSessionsPanel extends StatelessWidget {
  const _AdminAccountSessionsPanel({
    required this.app,
    required this.account,
    required this.actionsAllowed,
  });

  final AppController app;
  final AdminAccountMetadata account;
  final bool actionsAllowed;

  @override
  Widget build(BuildContext context) {
    final page = app.adminAccountSessionsPage;
    final first = page == null || page.sessions.isEmpty ? 0 : page.offset + 1;
    final last = page == null ? 0 : page.offset + page.sessions.length;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  context.l10n.accountSessions,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: context.l10n.refreshAccountSessions,
                onPressed:
                    app.adminAccountSessionsLoading ||
                        app.adminAccountActionBusyId != null ||
                        app.adminAccountSessionActionBusyId != null
                    ? null
                    : () => unawaited(
                        app.loadAdminAccountSessions(
                          userId: account.userId,
                          offset: page?.offset ?? 0,
                        ),
                      ),
                icon: app.adminAccountSessionsLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ],
          ),
          if (app.adminAccountSessionsError case final error?) ...[
            Semantics(
              label: context.l10n.couldntLoadTheAccountSessionList,
              child: Text(
                context.l10n.couldntLoadTheSessionListError(error),
                style: TextStyle(color: context.palette.red),
              ),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: app.adminAccountSessionsLoading
                  ? null
                  : () => unawaited(
                      app.loadAdminAccountSessions(
                        userId: account.userId,
                        offset: page?.offset ?? 0,
                      ),
                    ),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(context.l10n.retrySessionList),
            ),
          ],
          if (app.adminAccountSessionsLoading && page == null) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
            const SizedBox(height: 6),
            Text(context.l10n.loadingAccountSessions),
          ] else if (page case final value?) ...[
            Text(
              value.total == 0
                  ? context.l10n.noSessionsFound
                  : context.l10n.showingFirstLastOfAdmincountSessions(
                      first,
                      last,
                      adminCount(value.total),
                    ),
              style: TextStyle(color: context.palette.muted, fontSize: 12),
            ),
            if (value.sessions.isEmpty && value.total > 0)
              Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Text(context.l10n.noSessionsOnThisPage),
              ),
            ...value.sessions.map(
              (session) => _AdminAccountSessionTile(
                app: app,
                account: account,
                session: session,
                actionsAllowed: actionsAllowed,
              ),
            ),
            if (value.hasPrevious || value.hasNext) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed:
                        !value.hasPrevious ||
                            app.adminAccountSessionsLoading ||
                            app.adminAccountSessionActionBusyId != null
                        ? null
                        : () => unawaited(
                            app.previousAdminAccountSessionsPage(
                              userId: account.userId,
                            ),
                          ),
                    icon: const Icon(Icons.chevron_left_rounded),
                    label: Text(context.l10n.previousSessions),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed:
                        !value.hasNext ||
                            app.adminAccountSessionsLoading ||
                            app.adminAccountSessionActionBusyId != null
                        ? null
                        : () => unawaited(
                            app.nextAdminAccountSessionsPage(
                              userId: account.userId,
                            ),
                          ),
                    icon: const Icon(Icons.chevron_right_rounded),
                    label: Text(context.l10n.nextSessions),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _AdminAccountSessionTile extends StatelessWidget {
  const _AdminAccountSessionTile({
    required this.app,
    required this.account,
    required this.session,
    required this.actionsAllowed,
  });

  final bool actionsAllowed;

  final AppController app;
  final AdminAccountMetadata account;
  final AdminAccountSessionMetadata session;

  @override
  Widget build(BuildContext context) {
    final isBusy = app.adminAccountSessionActionBusyId == session.sessionId;
    final canRevoke =
        session.active &&
        app.adminAccountSessionActionBusyId == null &&
        app.adminAccountActionBusyId == null;
    String format(DateTime value) => adminDate(context, value, time: true);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: context.palette.blockFill(SurfaceScope.depthOf(context) + 1),
        borderRadius: BorderRadius.circular(AppDensity.of(context).radiusMd),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    session.deviceName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                StatusChip(
                  label: session.active
                      ? context.l10n.adminPanelAccountStatusActive
                      : session.revokedAt == null
                      ? context.l10n.adminStatusInactive
                      : context.l10n.revoked3,
                  tone: session.active
                      ? context.palette.lime
                      : context.palette.muted,
                ),
              ],
            ),
            DetailLine(label: context.l10n.sessionId, value: session.sessionId),
            DetailLine(label: context.l10n.deviceId, value: session.deviceId),
            DetailLine(
              label: context.l10n.createdAt,
              value: format(session.createdAt),
            ),
            DetailLine(
              label: context.l10n.accessExpires,
              value: format(session.accessExpiresAt),
            ),
            DetailLine(
              label: context.l10n.refreshExpires,
              value: format(session.refreshExpiresAt),
            ),
            DetailLine(
              label: context.l10n.revokedAt,
              value: session.revokedAt == null
                  ? '—'
                  : format(session.revokedAt!),
            ),
            if (session.active &&
                actionsAllowed &&
                app.canInstance(InstanceCapability.accountsWrite))
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: !canRevoke
                      ? null
                      : () => unawaited(
                          _confirmAdminAccountSessionRevocationOne(
                            context,
                            app,
                            account,
                            session,
                          ),
                        ),
                  icon: isBusy
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.logout_rounded),
                  label: Text(context.l10n.revokeSession),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Future<void> _confirmAdminAccountStatus(
  BuildContext context,
  AppController app,
  AdminAccountMetadata account,
  String status,
  AdminReauth reauth,
) async {
  final isDisabling = status == 'disabled';
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(
        isDisabling
            ? context.l10n.disableAccount2
            : context.l10n.adminReenableTitle,
      ),
      content: Text(
        isDisabling
            ? context.l10n.disableUsernameServerSessionsWillBe(account.username)
            : context.l10n.adminReenableBody(account.username),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(
            isDisabling
                ? context.l10n.disableAccount
                : context.l10n.adminReenableAction,
          ),
        ),
      ],
    ),
  );
  if (confirmed == true && context.mounted) {
    // Re-enabling needs no password.
    if (!isDisabling) {
      await app.setAdminAccountStatus(userId: account.userId, status: status);
      return;
    }
    await _withAdminPassword(context, reauth, (verifier) async {
      await app.setAdminAccountStatus(
        userId: account.userId,
        status: status,
        loginVerifier: verifier,
      );
    });
  }
}

/// Refusals other than a wrong password are shown as a notice; the
/// controller shows the rest.
Future<void> _withAdminPassword(
  BuildContext context,
  AdminReauth reauth,
  Future<void> Function(String? loginVerifier) action,
) async {
  final notices = AppNotices.of(context);
  try {
    await reauth.run(context, action);
  } catch (error) {
    if (context.mounted) notices.show(adminErrorText(context, error));
  }
}

Future<void> _confirmAdminAccountSessionRevocation(
  BuildContext context,
  AppController app,
  AdminAccountMetadata account,
  AdminReauth reauth,
) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.l10n.revokeAllSessions2),
      content: Text(
        context.l10n.revokeEveryActiveSessionForUsername(account.username),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(context.l10n.revokeSessions),
        ),
      ],
    ),
  );
  if (confirmed == true && context.mounted) {
    await _withAdminPassword(context, reauth, (verifier) async {
      await app.revokeAdminAccountSessions(
        userId: account.userId,
        loginVerifier: verifier,
      );
    });
  }
}

Future<void> _confirmAdminAccountSessionRevocationOne(
  BuildContext context,
  AppController app,
  AdminAccountMetadata account,
  AdminAccountSessionMetadata session,
) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(context.l10n.revokeThisSession),
      content: Text(
        context.l10n.revokeTheSessionOnDevicenameFor(
          session.deviceName,
          account.username,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(context.l10n.cancel2),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: Text(context.l10n.revokeSession),
        ),
      ],
    ),
  );
  if (confirmed == true && context.mounted) {
    await app.revokeAdminAccountSession(
      userId: account.userId,
      sessionId: session.sessionId,
    );
  }
}
