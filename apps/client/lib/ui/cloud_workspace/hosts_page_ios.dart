part of 'hosts_page.dart';

/// The iPhone list and its pushed folders share the catalog and actions of
/// CloudHostsPage. Keep the displayed record intact until _inVault resolves
/// it; in particular, do not look up a mixed-Vault row by host ID alone.
extension _IosCloudHosts on _HostsPageState {
  Widget _iosHostRow(
    BuildContext context,
    CloudHostCard item,
    bool online,
    VoidCallback? onTap,
  ) {
    final host = item.host;
    final source = item.source;
    final c = IosColors.of(context);
    final icon = HostSystemIcon(
      host: host,
      size: 22,
      cloud: item.cloudRunning || item.cloudPreferred,
      device: item.sourceDevice ?? item.liveDevice,
    );
    final issue = item.groupReferenceIssue ?? item.jumpHostRouteIssue;
    final metadata = [
      if (source != null) source.label,
      ?issue,
      if (item.liveDevice case final name?)
        context.l10n.hostWindowOnDevice(name),
    ];
    return Semantics(
      identifier: 'ssh-host-${host.id}',
      label: context.l10n.hostNameUsernameEndpointValuevalue(
        host.name,
        host.username,
        host.endpoint,
        item.group == null
            ? ''
            : '; ${context.l10n.groupGroupname(item.group!.name)}',
      ),
      child: IosHostRow(
        key: ValueKey('host_connect_${host.id}'),
        host: host,
        onTap: onTap,
        onOpenFiles: item.onSftp,
        canWrite: item.canWrite,
        online: online,
        leading: source == null
            ? icon
            : HomeVaultBadge(
                key: ValueKey('home_origin_${host.id}'),
                teamColor: source.color,
                label: source.label,
                child: icon,
              ),
        titleTrailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (host.isFavorite)
              Icon(
                Icons.star_rounded,
                key: ValueKey('ios_host_favorite_${host.id}'),
                color: c.orange,
                size: 17,
                semanticLabel: context.l10n.favorite,
              ),
            ?item.activity,
          ],
        ),
        details: metadata.isEmpty
            ? null
            : Text(
                metadata.join(' · '),
                style: IosType.footnote.copyWith(
                  color: issue == null ? c.secondaryLabel : c.warning,
                ),
              ),
      ),
    );
  }

  List<List<WorkspaceAction>> _iosAddMenu(
    BuildContext context, {
    required bool canAdd,
    required bool Function() current,
  }) {
    final create = widget.homeActions
        .where((a) => a.id == 'workspace_menu_new')
        .firstOrNull;
    return [
      [
        for (final protocol in HostProtocol.values)
          WorkspaceAction(
            'cloud_new_${protocol.name}',
            context.l10n.workspaceMenuNewHost(protocol.label),
            hostProtocolIcon(protocol),
            () {
              if (current()) {
                unawaited(
                  showCloudHostEditor(context, app, initialProtocol: protocol),
                );
              }
            },
            enabled: canAdd,
          ),
        for (final action in create?.children ?? const <WorkspaceAction>[])
          if (action.id == 'remote_console_on_device') action,
        for (final action in widget.homeActions)
          if (action.id == 'workspace_menu_local_terminal') action,
      ],
      [
        WorkspaceAction(
          'cloud_add_group',
          context.l10n.newGroup,
          Icons.create_new_folder_rounded,
          () {
            if (current()) unawaited(_editGroup(context));
          },
          enabled:
              app.activeVault?.canWrite == true &&
              app.activeVault?.status == 'active',
        ),
      ],
    ];
  }

  List<List<WorkspaceAction>> _iosMoreMenu(
    BuildContext context, {
    required bool mergeable,
  }) => [
    [
      if (mergeable)
        WorkspaceAction(
          'ios_cloud_merge_hosts',
          context.l10n.mpUiMergeWithSameAddress,
          Icons.call_merge_rounded,
          () => _mergeHosts(context),
        ),
      if (CloudAccessService(app).organizationsAvailable)
        WorkspaceAction(
          'home_organizations',
          context.l10n.cloudAccessOrganizations,
          Icons.groups_rounded,
          () => showOrganizationsDialog(
            context,
            service: CloudAccessService(app),
          ),
        ),
    ],
    [
      for (final action in widget.homeActions)
        if (action.id != 'workspace_menu_new' &&
            action.id != 'workspace_menu_local_terminal' &&
            (widget.files || action.id != 'workspace_menu_vaults'))
          action,
    ],
  ];

  Widget _iosHostHeader(
    BuildContext context, {
    required VaultDescriptor active,
    required bool mixed,
    required List<HostRecord> needsRepair,
    required bool Function() current,
  }) {
    final l10n = context.l10n;
    final c = IosColors.of(context);
    String label(VaultDescriptor v) => credentialVisibilityVaultMenuLabel(
      l10n,
      v,
      teamVaultDisplayName(app, v.id),
    );
    List<List<WorkspaceAction>> vaultSections() => [
      if (app.canMixHomeVaults)
        [
          for (final filter in VaultScopeFilter.values)
            if (filter == VaultScopeFilter.all || app.hasHomeTeams)
              WorkspaceAction(
                filter == VaultScopeFilter.all
                    ? 'cloud-vault-all'
                    : 'home_scope_${filter.name}',
                vaultFilterLabel(l10n, filter),
                switch (filter) {
                  VaultScopeFilter.all => Icons.layers_rounded,
                  VaultScopeFilter.personal => Icons.person_rounded,
                  VaultScopeFilter.team => Icons.groups_rounded,
                },
                () {
                  if (current()) {
                    app.filterHomeVaults(filter);
                  }
                },
                checked: mixed && app.homeFilter == filter,
              ),
        ],
      [
        for (final vault in app.vaults)
          WorkspaceAction(
            'cloud-vault-${vault.id}',
            label(vault),
            teamVaultIcon(app, vault.id),
            () {
              if (current()) {
                unawaited(_selectSource(vault.id));
              }
            },
            checked: !mixed && active.id == vault.id,
          ),
        for (final pending in app.pendingVaultAccess)
          WorkspaceAction(
            'cloud-vault-pending-${pending.vaultId}',
            '${pending.label} · ${l10n.vaultAccessPending}',
            Icons.hourglass_empty_rounded,
            () {},
            enabled: false,
          ),
      ],
    ];

    final name = mixed ? vaultFilterLabel(l10n, app.homeFilter) : label(active);
    final sync = app.syncDisplayStatus;
    final status = [
      if (!mixed && !active.canWrite && sync != 'read_only') l10n.readOnly,
      topBarSyncLabel(sync, app.pendingCount),
    ].join(' · ');
    final selector = Row(
      children: [
        Icon(syncIcon(sync), color: syncColor(context, sync), size: 20),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                style: IosType.headline.copyWith(color: c.label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                status,
                style: IosType.footnote.copyWith(color: c.secondaryLabel),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        if (app.canMixHomeVaults || app.pendingVaultAccess.isNotEmpty) ...[
          const SizedBox(width: 6),
          IosUpDownChevron(color: c.secondaryLabel),
        ],
      ],
    );
    final failures = app.homeVaultFailures.where(app.homeIncludesVault);
    final badGroups = mixed
        ? const <GroupRecord>[]
        : app.groupsNeedingParentRepair;
    final windowSets = app.homeRecords.windowCombinations;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IosListSection(
          margin: const EdgeInsets.fromLTRB(
            IosMetrics.sectionMargin,
            0,
            IosMetrics.sectionMargin,
            12,
          ),
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 6, 6),
              child: Row(
                children: [
                  Expanded(
                    child:
                        !app.canMixHomeVaults && app.pendingVaultAccess.isEmpty
                        ? selector
                        : IosPullDownButton(
                            key: const ValueKey('home_vault_switch'),
                            semanticLabel: '${l10n.vaults} · $name',
                            sections: vaultSections,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: selector,
                            ),
                          ),
                  ),
                  if (mixed && app.visibleHomeVaultsLoading)
                    const CupertinoActivityIndicator(),
                  CupertinoButton(
                    key: const ValueKey('home_members'),
                    padding: EdgeInsets.zero,
                    onPressed: () => manageVaultMembers(context, app),
                    child: Icon(
                      Icons.people_alt_rounded,
                      semanticLabel: l10n.cloudAccessTabMembers,
                      color: c.tint,
                    ),
                  ),
                ],
              ),
            ),
            if (mixed && failures.isNotEmpty)
              IosListRow(
                title: Text(
                  '${l10n.requestFailed} · ${failures.map(app.vaultNameFor).join(', ')}',
                ),
                leading: IosIconTile(icon: IosIcons.warning, color: c.warning),
                onTap: _refreshCatalog,
              ),
            if (needsRepair.isNotEmpty)
              IosListRow(
                key: const ValueKey('host_group_reference_repair_warning'),
                leading: IosIconTile(icon: IosIcons.warning, color: c.warning),
                title: Text(
                  l10n.hostsReferenceUnavailableGroups(needsRepair.length),
                ),
                accessory: active.canWrite
                    ? IosRowAccessory.chevron
                    : IosRowAccessory.none,
                onTap: active.canWrite
                    ? () => _editHost(context, needsRepair.first)
                    : null,
              ),
            if (badGroups.isNotEmpty)
              IosListRow(
                leading: IosIconTile(icon: IosIcons.warning, color: c.warning),
                title: Text(
                  l10n.countGroupParentRelationshipSAre(badGroups.length),
                ),
                accessory: active.canWrite
                    ? IosRowAccessory.chevron
                    : IosRowAccessory.none,
                onTap: active.canWrite
                    ? () => _editGroup(context, badGroups.first)
                    : null,
              ),
          ],
        ),
        if (!mixed && windowSets.isNotEmpty)
          IosListSection(
            header: l10n.windowSets,
            children: [
              for (final recipe in windowSets)
                IosSwipeActionCell(
                  key: ValueKey('window-combination-${recipe.id}'),
                  fullSwipe: false,
                  trailing: [
                    if (active.canWrite && !widget.openingCombination)
                      IosSwipeAction(
                        label: l10n.delete,
                        icon: IosIcons.delete,
                        color: c.destructive,
                        destructive: true,
                        onTap: () async {
                          if (!current()) return;
                          try {
                            await app.saveWindowCombinations(
                              app.windowCombinations
                                  .where((r) => r.id != recipe.id)
                                  .toList(),
                            );
                          } catch (_) {
                            if (context.mounted) {
                              IosToast.show(
                                context,
                                l10n.couldntDeleteTheWindowSetUnlock,
                                kind: IosToastKind.warning,
                              );
                            }
                          }
                        },
                      ),
                  ],
                  child: IosListRow(
                    title: Text(recipe.name),
                    value: '${recipe.panes.length}',
                    leading: IosIconTile(
                      icon: Icons.dashboard_rounded,
                      color: c.indigo,
                    ),
                    onTap: widget.openingCombination
                        ? null
                        : () => widget.onOpenWindowCombination(recipe),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  List<WorkspaceAction> _iosGroupActions(
    BuildContext context,
    GroupRecord group,
    bool editable,
    bool Function() current,
  ) => [
    if (editable) ...[
      WorkspaceAction(
        'cloud-group-save-layout-${group.id}',
        context.l10n.saveCurrentWindowLayout,
        Icons.dashboard_customize_rounded,
        () {
          if (current()) unawaited(widget.onSaveGroupLayout(group));
        },
      ),
      WorkspaceAction(
        'cloud-group-reset-layout-${group.id}',
        context.l10n.resetLayout,
        Icons.restart_alt,
        () {
          if (current()) unawaited(widget.onResetGroupLayout(group));
        },
      ),
    ],
    if (app.recordHistorySupported)
      WorkspaceAction(
        'server_group_history_${group.id}',
        context.l10n.recordHistoryTitle,
        Icons.history_rounded,
        () {
          if (current()) {
            unawaited(
              showRecordHistoryDialog(
                context,
                app: app,
                recordId: group.id,
                recordName: group.name,
              ),
            );
          }
        },
      ),
  ];

  Future<void> _deleteIosGroup(GroupRecord group) async {
    final auth = app.authScopeToken;
    final selection = app.vaultSelectionToken;
    final hosts = app.hosts.where((h) => h.groupId == group.id).length;
    final children = app.groups.where((g) => g.parentId == group.id).length;
    final l10n = context.l10n;
    if (hosts > 0 || children > 0) {
      IosToast.show(
        context,
        l10n.moveOrUnassignHostcountHostS(hosts, children, group.name),
        kind: IosToastKind.warning,
      );
      return;
    }
    final confirmed = await showIosDestructiveConfirm(
      context,
      title: l10n.deleteGroup4,
      message: l10n.groupsDeleteConfirmBody(group.name),
      action: l10n.deleteGroup3,
      actionKey: const ValueKey('server_group_delete_confirm'),
    );
    if (!confirmed ||
        !mounted ||
        app.workspaceLocked ||
        app.authScopeToken != auth ||
        app.vaultSelectionToken != selection ||
        app.activeVault?.canWrite != true) {
      return;
    }
    try {
      await app.deleteGroup(group);
    } catch (error) {
      if (mounted) {
        IosToast.show(
          context,
          groupMutationError(app, error),
          kind: IosToastKind.warning,
        );
      }
    }
  }
}
