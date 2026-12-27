/// "Remove this person": what is left to do, read from the server after every
/// action, so the panel can be closed and opened again at any point.
///
/// From the admin console it covers the whole account; with `orgId` it is
/// limited to one organization and uses that organization's own routes.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../cloud/cloud_access_service.dart';
import '../domain/instance_access.dart';
import '../l10n/l10n.dart';
import 'admin_reauth.dart';
import 'app_theme.dart';
import 'cloud_access/cloud_access_common.dart';
import 'cloud_access/credential_replacement_panel.dart';
import 'cloud_access/team_vaults.dart' show showVaultAccessDialog;
import 'cloud_access/vault_managers_dialog.dart';

Future<void> showOffboardingPanel(
  BuildContext context, {
  required AppController app,
  required String userId,
  required String username,
  String? orgId,
}) => showAdminSideSheet(
  context: context,
  app: app,
  title: context.l10n.offboardTitle(username),
  closeKey: 'offboard_close',
  allowed: orgId != null
      ? null
      : () => app.canInstance(InstanceCapability.accountsRead),
  builder: (_) => OffboardingPanel(
    app: app,
    userId: userId,
    username: username,
    orgId: orgId,
  ),
);

Iterable<Map<String, dynamic>> _objects(Object? list) => ((list ?? []) as List)
    .map((item) => (item as Map).cast<String, dynamic>());

class OffboardingPanel extends StatefulWidget {
  const OffboardingPanel({
    required this.app,
    required this.userId,
    required this.username,
    this.orgId,
    super.key,
  });

  final AppController app;
  final String userId;
  final String username;
  final String? orgId;

  @override
  State<OffboardingPanel> createState() => _OffboardingPanelState();
}

class _OffboardingPanelState extends State<OffboardingPanel> {
  late final AdminReauth _reauth = AdminReauth(widget.app);
  Map<String, dynamic>? _data;
  Object? _loadError;
  Object? _actionError;
  bool _busy = false;
  int _request = 0;

  AppController get app => widget.app;
  CloudAccessService<AppController> get service => CloudAccessService(app);
  bool get _instance => widget.orgId == null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _reauth.forget();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    Map<String, dynamic>? data;
    Object? error;
    try {
      data = _instance
          ? await service.api.adminOffboarding(widget.userId)
          : await service.api.memberOffboarding(widget.orgId!, widget.userId);
    } catch (caught) {
      error = caught;
    }
    if (!mounted || request != _request) return;
    setState(() {
      _loadError = error;
      if (data != null) _data = data;
    });
  }

  /// One action at a time, and the state afterwards comes from the server,
  /// also when it refused.
  Future<void> _act(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _actionError = null;
    });
    Object? error;
    try {
      await action();
    } catch (caught) {
      error = caught;
    }
    if (!mounted) return;
    setState(() => _actionError = error);
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _disable() async {
    final l10n = context.l10n;
    if (!await confirmCloudAction(
      context,
      title: l10n.disableAccount2,
      message: l10n.disableUsernameServerSessionsWillBe(widget.username),
      action: l10n.disableAccount,
    )) {
      return;
    }
    await _act(() async {
      if (!mounted) return;
      await _reauth.run(context, (verifier) async {
        await app.api!.setAdminAccountStatus(
          userId: widget.userId,
          status: 'disabled',
          loginVerifier: verifier,
        );
      });
    });
  }

  Future<void> _revokeSessions() async {
    final l10n = context.l10n;
    if (!await confirmCloudAction(
      context,
      title: l10n.revokeAllSessions2,
      message: l10n.revokeEveryActiveSessionForUsername(widget.username),
      action: l10n.revokeSessions,
    )) {
      return;
    }
    await _act(() async {
      if (!mounted) return;
      await _reauth.run(context, (verifier) async {
        await app.api!.revokeAdminAccountSessions(
          userId: widget.userId,
          loginVerifier: verifier,
        );
      });
    });
  }

  Future<void> _removeFrom(String orgId, String orgName) async {
    final l10n = context.l10n;
    final owned = _objects(
      _data?['owned_team_vaults'],
    ).where((vault) => vault['org_id'] == orgId).length;
    if (!await confirmCloudAction(
      context,
      title: l10n.offboardRemoveTitle(widget.username, orgName),
      message: owned > 0
          ? l10n.offboardRemoveDetachMessage('$owned')
          : l10n.offboardRemoveMessage,
      action: l10n.cloudAccessRemove,
    )) {
      return;
    }
    await _act(() async {
      if (!mounted) return;
      if (_instance) {
        await _reauth.run(context, (verifier) async {
          await service.api.adminRemoveOrganizationMember(
            orgId,
            widget.userId,
            detachVaults: owned > 0,
            loginVerifier: verifier,
          );
        });
      } else {
        await service.api.removeMember(
          orgId,
          widget.userId,
          keepVaults: owned == 0,
        );
      }
      await app.refreshVaultOrganizations();
    });
  }

  Future<void> _openVault(String vaultId) async {
    await showVaultAccessDialog(context, service: service, vaultId: vaultId);
    if (mounted) await _load();
  }

  String _vaultName(String vaultId) => app.vaultNameFor(vaultId);

  bool _ownsVault(String vaultId) => app.vaults.any(
    (vault) => vault.id == vaultId && vault.role == 'owner',
  );

  /// The owner, or a manager: both may rotate a Vault's keys.
  bool _looksAfter(String vaultId) =>
      _ownsVault(vaultId) ||
      app.vaults.any(
        (vault) => vault.id == vaultId && app.isActingVaultManager(vault),
      );

  Future<void> _appointManager(String vaultId) async {
    await showVaultManagersDialog(context, app: app, vaultId: vaultId);
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final data = _data;
    final red = TextStyle(color: palette.red);
    return Column(
      key: ValueKey('offboard_panel_${widget.userId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_actionError case final error?)
          Text(
            adminErrorText(context, error),
            key: const ValueKey('offboard_action_error'),
            style: red,
          ),
        if (_loadError case final error?) ...[
          Text(adminErrorText(context, error), style: red),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('offboard_retry'),
              onPressed: _busy ? null : () => unawaited(_load()),
              icon: const Icon(Icons.restart_alt_rounded),
              label: Text(l10n.retry),
            ),
          ),
        ],
        ValueListenableBuilder(
          valueListenable: _reauth.asking,
          builder: (_, asking, _) =>
              !asking && (_busy || (data == null && _loadError == null))
              ? const LinearProgressIndicator()
              : const SizedBox.shrink(),
        ),
        if (data != null) ..._steps(context, data),
      ],
    );
  }

  List<Widget> _steps(BuildContext context, Map<String, dynamic> data) {
    final l10n = context.l10n;
    final palette = context.palette;
    final muted = TextStyle(fontSize: 12, color: palette.muted);
    var number = 0;
    Widget step(
      String id,
      String title, {
      required bool done,
      required List<Widget> children,
    }) => CloudAccessSection(
      key: ValueKey('offboard_step_$id'),
      title: '${++number}. $title',
      trailing: Text(
        done ? l10n.offboardDone : l10n.offboardPending,
        key: ValueKey('offboard_state_$id'),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: done ? palette.accent : palette.orange,
        ),
      ),
      children: children,
    );
    Widget none() => Text(l10n.offboardNothing, style: muted);
    Widget line(
      String title,
      List<String> details, {
      Widget? trailing,
      Key? key,
    }) => Padding(
      key: key,
      padding: const EdgeInsets.symmetric(vertical: 5),
      // The action drops below the text when both do not fit.
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: const TextStyle(fontSize: 13)),
              for (final detail in details) Text(detail, style: muted),
            ],
          ),
          ?trailing,
        ],
      ),
    );

    final account = (data['account'] as Map?)?.cast<String, dynamic>();
    final organizations = _objects(data['organizations']).toList();
    final owned = _objects(data['owned_team_vaults']).toList();
    final rotations = _objects(data['rotations']).toList();
    final direct = _objects(data['direct_vaults']).toList();
    final canWriteAccounts = app.canInstance(InstanceCapability.accountsWrite);
    final canRemove =
        !_instance || app.canInstance(InstanceCapability.organizationsWrite);

    return [
      if (account != null)
        () {
          final status = '${account['status']}';
          final sessions = account['active_sessions'] as int;
          return step(
            'account',
            l10n.offboardStepAccount,
            done: status != 'active' && sessions == 0,
            children: [
              line(switch (status) {
                'active' => l10n.adminPanelAccountStatusActive,
                'disabled' => l10n.adminPanelAccountStatusDisabled,
                'deleting' => l10n.adminPanelAccountStatusDeleting,
                _ => status,
              }, [
                l10n.offboardSessions(
                  '$sessions',
                  '${account['active_devices']}',
                ),
              ]),
              if (canWriteAccounts && status == 'active')
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonal(
                    key: const ValueKey('offboard_disable'),
                    onPressed: _busy ? null : () => unawaited(_disable()),
                    child: Text(l10n.disableAccount),
                  ),
                )
              else if (canWriteAccounts &&
                  status == 'disabled' &&
                  sessions > 0)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonal(
                    key: const ValueKey('offboard_revoke'),
                    onPressed: _busy
                        ? null
                        : () => unawaited(_revokeSessions()),
                    child: Text(l10n.revokeAllSessions),
                  ),
                ),
            ],
          );
        }(),
      step(
        'vaults',
        l10n.offboardStepVaults,
        done: owned.isEmpty,
        children: [
          if (owned.isEmpty) none(),
          for (final vault in owned)
            line(
              _vaultName('${vault['vault_id']}'),
              [
                '${vault['org_name']}',
                vault['other_key_holders'] == 0
                    ? l10n.offboardOnlyKeyHolder
                    : l10n.offboardKeyHolders('${vault['other_key_holders']}'),
                if (app.vaultManagersAvailable)
                  if (vault['managers'] case final List names)
                    names.isEmpty
                        ? l10n.vaultManagerNobodyCanTakeOver
                        : l10n.vaultManagerCanTakeOver(names.join(', ')),
              ],
              key: ValueKey('offboard_vault_${vault['vault_id']}'),
              trailing:
                  app.vaultManagersAvailable &&
                      vault['other_key_holders'] == 0 &&
                      _ownsVault('${vault['vault_id']}')
                  ? TextButton(
                      key: ValueKey('offboard_appoint_${vault['vault_id']}'),
                      onPressed: _busy
                          ? null
                          : () => unawaited(
                              _appointManager('${vault['vault_id']}'),
                            ),
                      child: Text(l10n.vaultManagerAppoint),
                    )
                  : null,
            ),
        ],
      ),
      step(
        'organizations',
        l10n.offboardStepOrganizations,
        done: organizations.isEmpty,
        children: [
          if (organizations.isEmpty) none(),
          for (final org in organizations)
            line(
              '${org['name']}',
              [
                switch ('${org['role']}') {
                  'owner' => l10n.cloudAccessOrgRoleOwner,
                  'admin' => l10n.cloudAccessOrgRoleAdmin,
                  'editor' => l10n.orgMemberEditor,
                  _ => l10n.cloudAccessOrgRoleMember,
                },
                if (org['sole_active_owner'] == true) l10n.offboardSoleOwner,
              ],
              key: ValueKey('offboard_org_${org['org_id']}'),
              trailing: canRemove
                  ? TextButton(
                      key: ValueKey('offboard_remove_${org['org_id']}'),
                      onPressed: _busy || org['sole_active_owner'] == true
                          ? null
                          : () => unawaited(
                              _removeFrom(
                                '${org['org_id']}',
                                '${org['name']}',
                              ),
                            ),
                      child: Text(l10n.cloudAccessRemove),
                    )
                  : null,
            ),
        ],
      ),
      step(
        'keys',
        l10n.offboardStepKeys,
        done: rotations.isEmpty && direct.isEmpty,
        children: [
          if (rotations.isEmpty && direct.isEmpty) none(),
          // Rotating stays a confirmed action of the owner or a manager.
          for (final rotation in rotations)
            line(
              _vaultName('${rotation['vault_id']}'),
              [l10n.offboardOwner('${rotation['owner_username']}')],
              key: ValueKey('offboard_rotation_${rotation['vault_id']}'),
              trailing: _looksAfter('${rotation['vault_id']}')
                  ? TextButton(
                      key: ValueKey('offboard_open_${rotation['vault_id']}'),
                      onPressed: _busy
                          ? null
                          : () => unawaited(
                              _openVault('${rotation['vault_id']}'),
                            ),
                      child: Text(l10n.offboardOpen),
                    )
                  : null,
            ),
          if (direct.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(l10n.offboardSharedDirect, style: muted),
            for (final vault in direct)
              line(
                _vaultName('${vault['vault_id']}'),
                [
                  l10n.offboardOwner('${vault['owner_username']}'),
                  switch ('${vault['role']}') {
                    'viewer' => l10n.cloudAccessRoleViewer,
                    _ => l10n.cloudAccessRoleEditor,
                  },
                ],
                key: ValueKey('offboard_direct_${vault['vault_id']}'),
              ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('offboard_replace_credentials'),
              onPressed: () => unawaited(
                showCredentialReplacementPanel(
                  context,
                  app: app,
                  userId: widget.userId,
                  username: widget.username,
                  knownVaultIds: {
                    for (final vault in [...owned, ...rotations, ...direct])
                      '${vault['vault_id']}',
                  },
                ),
              ),
              child: Text(l10n.credReplaceAction),
            ),
          ),
        ],
      ),
    ];
  }
}
