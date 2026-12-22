/// The `/admin/roles` section: who administers this instance. Root comes from
/// the server's configuration; root gives, changes and removes the others.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../app_controller.dart';
import '../cloud/cloud_access_service.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_offboarding.dart';
import 'admin_panel.dart';
import 'admin_reauth.dart';
import 'app_density.dart';
import 'app_theme.dart';
import 'cloud_access/cloud_access_common.dart';
import 'settings_scaffold.dart';
import 'surfaces.dart';

@immutable
class InstanceRoleEntry {
  InstanceRoleEntry(Map<String, dynamic> json)
    : userId = json['user_id'] as String,
      username = json['username'] as String,
      role = json['role'] as String,
      status = json['status'] as String,
      mfaEnabled = json['mfa_enabled'] == true,
      grantedBy = json['granted_by_username'] as String?,
      grantedAt = DateTime.tryParse(json['granted_at'] as String? ?? '');

  final String userId;
  final String username;
  final String role;
  final String status;
  final bool mfaEnabled;
  final String? grantedBy;
  final DateTime? grantedAt;

  bool get isRoot => role == 'root';
}

typedef InstanceRoles = ({
  List<InstanceRoleEntry> entries,

  /// False when nobody can set two-step sign-in up on this server, so no
  /// stored role takes effect.
  bool twoStepAvailable,
});

Future<InstanceRoles> loadInstanceRolesPage(AppController app) async {
  final json = await CloudAccessService(app).api.adminRoles();
  return (
    entries: [
      for (final item in (json['roles'] as List))
        InstanceRoleEntry((item as Map).cast<String, dynamic>()),
    ],
    twoStepAvailable: json['two_step_available'] != false,
  );
}

Future<List<InstanceRoleEntry>> loadInstanceRoles(AppController app) async =>
    (await loadInstanceRolesPage(app)).entries;

/// Gives [role] to an account, or removes its role with null. Asks for the
/// password, and for confirmation before removing. Errors are thrown.
Future<bool> changeInstanceRole(
  BuildContext context,
  AppController app,
  AdminReauth reauth, {
  required String userId,
  required String username,
  required String? role,
}) async {
  final l10n = context.l10n;
  if (role == null) {
    reauth.asking.value = true;
    final confirmed = await confirmCloudAction(
      context,
      title: l10n.adminRoleRemoveTitle(username),
      message: l10n.adminRoleRemoveMessage,
      action: l10n.adminRoleRemove,
    );
    reauth.asking.value = false;
    if (!confirmed) return false;
  }
  if (!context.mounted) return false;
  return reauth.run(context, (verifier) async {
    final api = CloudAccessService(app).api;
    // Without instance roles there is no verifier and no such route.
    if (verifier == null) return;
    if (role == null) {
      await api.adminRemoveRole(userId, verifier);
    } else {
      await api.adminSetRole(userId, role, verifier);
    }
  });
}

/// The buttons that change one account's role; only for `roles.write`.
class InstanceRoleButtons extends StatelessWidget {
  const InstanceRoleButtons({
    required this.current,
    required this.enabled,
    required this.onChange,
    super.key,
  });

  /// `admin`, `auditor` or null.
  final String? current;
  final bool enabled;
  final ValueChanged<String?> onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        if (current != 'admin')
          OutlinedButton(
            key: const ValueKey('admin_role_make_admin'),
            onPressed: enabled ? () => onChange('admin') : null,
            child: Text(l10n.adminRoleMakeAdmin),
          ),
        if (current != 'auditor')
          OutlinedButton(
            key: const ValueKey('admin_role_make_auditor'),
            onPressed: enabled ? () => onChange('auditor') : null,
            child: Text(l10n.adminRoleMakeAuditor),
          ),
        if (current != null)
          TextButton(
            key: const ValueKey('admin_role_remove'),
            onPressed: enabled ? () => onChange(null) : null,
            child: Text(l10n.adminRoleRemove),
          ),
      ],
    );
  }
}

/// Role and "Remove this person" of one account, inside its details panel.
class AdminAccountRoleArea extends StatelessWidget {
  const AdminAccountRoleArea({
    required this.app,
    required this.userId,
    required this.username,
    required this.entry,
    required this.busy,
    required this.onChange,
    required this.onClosedOffboarding,
    super.key,
  });

  final AppController app;
  final String userId;
  final String username;

  /// The account's stored or configured role, if it has one.
  final InstanceRoleEntry? entry;
  final bool busy;
  final ValueChanged<String?> onChange;
  final VoidCallback onClosedOffboarding;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    final self = app.isCurrentAdminAccount(userId);
    final root = app.instanceAccess.isRoot;
    final protected = entry != null && !root;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            '${l10n.adminRoleLabel}: ${instanceRoleLabel(l10n, entry?.role)}',
            key: const ValueKey('admin_account_role'),
            style: const TextStyle(fontSize: 13),
          ),
        ),
        if (entry case final entry? when !entry.mfaEnabled)
          Text(
            entry.isRoot ? l10n.adminRoleTwoStepOff : l10n.adminRoleInactive,
            style: TextStyle(fontSize: 12, color: palette.orange),
          ),
        if (entry?.isRoot ?? false)
          Text(l10n.adminRoleServerConfigured, style: muted)
        else if (app.canInstance(InstanceCapability.rolesWrite) && !self)
          InstanceRoleButtons(
            current: entry?.role,
            enabled: !busy,
            onChange: onChange,
          ),
        if (protected && app.canInstance(InstanceCapability.accountsWrite))
          Text(l10n.adminRoleProtected, style: muted)
        else if (app.canInstance(InstanceCapability.accountsWrite) && !self)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: FilledButton.tonalIcon(
              key: const ValueKey('admin_account_offboard'),
              onPressed: busy
                  ? null
                  : () async {
                      await showOffboardingPanel(
                        context,
                        app: app,
                        userId: userId,
                        username: username,
                      );
                      onClosedOffboarding();
                    },
              icon: const Icon(Icons.person_remove_outlined),
              label: Text(l10n.offboardAction),
            ),
          ),
      ],
    );
  }
}

/// Key it by account and server: what it loaded belongs to one scope.
class AdminRolesSection extends StatefulWidget {
  const AdminRolesSection({required this.app, super.key});

  final AppController app;

  @override
  State<AdminRolesSection> createState() => _AdminRolesSectionState();
}

class _AdminRolesSectionState extends State<AdminRolesSection> {
  List<InstanceRoleEntry>? _roles;
  bool _twoStepAvailable = true;
  Object? _error;
  bool _loading = false;
  String? _openId;
  int _request = 0;

  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    InstanceRoles? loaded;
    Object? error;
    try {
      loaded = await loadInstanceRolesPage(app);
    } catch (caught) {
      error = caught;
    }
    if (!mounted || request != _request) return;
    setState(() {
      _loading = false;
      _error = error;
      if (loaded != null) {
        _roles = loaded.entries;
        _twoStepAvailable = loaded.twoStepAvailable;
      }
    });
  }

  Future<void> _open(InstanceRoleEntry entry) async {
    if (_openId != null) return;
    setState(() => _openId = entry.userId);
    await showAdminSideSheet(
      context: context,
      app: app,
      title: context.l10n.adminRoleDetailsTitle,
      closeKey: 'admin_role_close',
      allowed: () => app.canInstance(InstanceCapability.overviewRead),
      builder: (_) => _RoleDetails(
        app: app,
        entry: entry,
        onChanged: () {
          if (mounted) unawaited(_load());
        },
      ),
    );
    if (mounted) setState(() => _openId = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final roles = _roles;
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
                        l10n.adminRoleSection,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (app.canInstance(InstanceCapability.rolesWrite))
                      TextButton.icon(
                        key: const ValueKey('admin_roles_give'),
                        // A role is given from the account's details.
                        onPressed: () => AdminPanel.requestSection('users'),
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(l10n.adminRoleGive),
                      ),
                    IconButton(
                      key: const ValueKey('admin_roles_refresh'),
                      tooltip: l10n.refresh,
                      onPressed: _loading ? null : () => unawaited(_load()),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                if (_loading) const LinearProgressIndicator(),
                if (_error case final error?)
                  Text(
                    adminErrorText(context, error),
                    style: TextStyle(color: palette.red),
                  ),
                if (!_twoStepAvailable)
                  Text(
                    l10n.adminRoleNoTwoStepServer,
                    key: const ValueKey('admin_roles_no_two_step'),
                    style: TextStyle(color: palette.orange, fontSize: 12),
                  ),
                if (roles != null && roles.isEmpty)
                  Text(
                    l10n.adminRoleEmpty,
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  )
                else if (roles != null) ...[
                  const SizedBox(height: 10),
                  _RolesTable(
                    roles: roles,
                    openId: _openId,
                    onOpen: (entry) => unawaited(_open(entry)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

String _grantedText(InstanceRoleEntry entry, AppLocalizations l10n) {
  if (entry.isRoot) return l10n.adminRoleServerConfigured;
  return [
    ?entry.grantedBy,
    if (entry.grantedAt case final at?)
      DateFormat.yMMMd().format(at.toLocal()),
  ].join(' · ');
}

class _TwoStepState extends StatelessWidget {
  const _TwoStepState({required this.entry});

  final InstanceRoleEntry entry;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    if (entry.mfaEnabled) {
      return Text(
        context.l10n.adminRoleTwoStepOn,
        style: const TextStyle(fontSize: 12),
      );
    }
    return Row(
      key: ValueKey('admin_role_no_mfa_${entry.userId}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.warning_amber_rounded, size: 14, color: palette.orange),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            context.l10n.adminRoleTwoStepOff,
            style: TextStyle(fontSize: 12, color: palette.orange),
          ),
        ),
      ],
    );
  }
}

class _RolesTable extends StatelessWidget {
  const _RolesTable({
    required this.roles,
    required this.openId,
    required this.onOpen,
  });

  final List<InstanceRoleEntry> roles;
  final String? openId;
  final ValueChanged<InstanceRoleEntry> onOpen;

  /// Below this each row becomes a block of lines.
  static const double _compactBelow = 620;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final head = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: palette.muted,
    );
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < _compactBelow;
        return Container(
          key: const ValueKey('admin_roles_table'),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: palette.blockFill(SurfaceScope.depthOf(context) + 1),
            borderRadius: BorderRadius.circular(
              AppDensity.of(context).radiusMd,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact)
                  Container(
                    color: palette.surfaceSoft,
                    padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Text(l10n.adminUsersColumnUser, style: head),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(l10n.adminRoleColumnRole, style: head),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            l10n.adminRoleColumnTwoStep,
                            style: head,
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            l10n.adminRoleColumnGranted,
                            style: head,
                          ),
                        ),
                      ],
                    ),
                  ),
                for (final entry in roles)
                  InkWell(
                    key: ValueKey('admin_role_${entry.userId}'),
                    onTap: () => onOpen(entry),
                    child: Container(
                      color: entry.userId == openId
                          ? palette.lime.withValues(alpha: .14)
                          : null,
                      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                      child: compact
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.username,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  instanceRoleLabel(l10n, entry.role),
                                  style: muted,
                                ),
                                if (!entry.mfaEnabled)
                                  _TwoStepState(entry: entry),
                              ],
                            )
                          : Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: Text(
                                    entry.username,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  flex: 2,
                                  child: Text(
                                    instanceRoleLabel(l10n, entry.role),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                                Expanded(
                                  flex: 2,
                                  child: _TwoStepState(entry: entry),
                                ),
                                Expanded(
                                  flex: 3,
                                  child: Text(
                                    _grantedText(entry, l10n),
                                    overflow: TextOverflow.ellipsis,
                                    style: muted,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RoleDetails extends StatefulWidget {
  const _RoleDetails({
    required this.app,
    required this.entry,
    required this.onChanged,
  });

  final AppController app;
  final InstanceRoleEntry entry;
  final VoidCallback onChanged;

  @override
  State<_RoleDetails> createState() => _RoleDetailsState();
}

class _RoleDetailsState extends State<_RoleDetails> {
  late final AdminReauth _reauth = AdminReauth(widget.app);
  late InstanceRoleEntry _entry = widget.entry;
  Object? _error;
  bool _busy = false;

  @override
  void dispose() {
    _reauth.forget();
    super.dispose();
  }

  Future<void> _change(String? role) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    var changed = false;
    Object? error;
    InstanceRoleEntry? next;
    try {
      changed = await changeInstanceRole(
        context,
        widget.app,
        _reauth,
        userId: _entry.userId,
        username: _entry.username,
        role: role,
      );
      if (changed && role != null) {
        next = (await loadInstanceRoles(
          widget.app,
        )).where((item) => item.userId == _entry.userId).firstOrNull;
      }
    } catch (caught) {
      error = caught;
    }
    widget.onChanged();
    if (!mounted) return;
    // Nothing is left to show once the role is gone.
    if (changed && role == null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = error;
      if (next != null) _entry = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    final entry = _entry;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.username,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(instanceRoleLabel(l10n, entry.role)),
        const SizedBox(height: 4),
        Text('${l10n.adminRoleColumnTwoStep}:', style: muted),
        _TwoStepState(entry: entry),
        if (!entry.mfaEnabled && !entry.isRoot)
          Text(l10n.adminRoleInactive, style: muted),
        const SizedBox(height: 6),
        Text(_grantedText(entry, l10n), style: muted),
        const SizedBox(height: 10),
        if (_error case final error?)
          Text(
            adminErrorText(context, error),
            style: TextStyle(color: palette.red),
          ),
        // Root rows are configured on the server and read only.
        if (!entry.isRoot &&
            widget.app.canInstance(InstanceCapability.rolesWrite) &&
            !widget.app.isCurrentAdminAccount(entry.userId))
          InstanceRoleButtons(
            current: entry.role,
            enabled: !_busy,
            onChange: (role) => unawaited(_change(role)),
          ),
        ValueListenableBuilder(
          valueListenable: _reauth.asking,
          builder: (_, asking, _) => _busy && !asking
              ? const LinearProgressIndicator()
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
