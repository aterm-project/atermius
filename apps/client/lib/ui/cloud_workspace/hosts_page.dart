import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../api/api_client.dart';
import '../../app_controller.dart';
import '../../cloud/cloud_access_service.dart' show CloudAccessService;
import '../../domain/connection_source.dart';
import '../../domain/host_merge.dart';
import '../../domain/host_sort.dart';
import '../../domain/models.dart';
import '../../domain/quick_connect.dart';
import '../../domain/window_combination.dart';
import '../../l10n/l10n.dart';
import '../../remote_access/contracts.dart' show RemoteDirectory;
import '../../ssh/cloud_ssh.dart';
import '../../ssh/scp_transfer_types.dart';
import '../../telnet/telnet_ui.dart' show hostProtocolIcon;
import '../app_density.dart';
import '../app_motion.dart';
import '../app_theme.dart';
import '../cloud_access/organizations_page.dart';
import '../cloud_access/share_host_dialog.dart' show showCloudShareDialog;
import '../cloud_access/team_vaults.dart';
import '../cloud_ssh.dart';
import '../connection_source_field.dart';
import '../credential_visibility/credential_visibility_widgets.dart';
import '../device_host_windows.dart';
import '../dialog_frames.dart';
import '../file_engine_choice.dart';
import '../group_session_layout.dart';
import '../home_add_sharing_row.dart';
import '../home_vault_switch.dart';
import '../host_activity_ui.dart';
import '../host_attachments_dialog.dart';
import '../host_card_layout.dart';
import '../host_search_field.dart';
import '../host_search_palette.dart';
import '../host_system_icon.dart';
import '../ios_native/ios_hosts_tab.dart';
import '../ios_native/ios_native.dart';
import '../mcp_ui_protected.dart';
import '../mcp_ui_scope.dart';
import '../multi_protocol_dialogs.dart';
import '../record_history_dialog.dart';
import '../vault_members.dart';
import '../vault_record_editors.dart';
import '../window_combinations.dart';
import '../workspace_controls.dart';
import '../workspace_widgets.dart';
import 'group_editor.dart';
import 'host_actions.dart';
import 'host_card.dart';
import 'page_widgets.dart';
import 'sync_status.dart';

part 'hosts_page_ios.dart';

class CloudHostsPage extends StatefulWidget {
  const CloudHostsPage({
    super.key,
    this.files = false,
    this.iosNavigator,
    this.homeActions = const [],
    required this.onQuickConnect,
    required this.app,
    required this.onOpenWindowCombination,
    required this.openingCombination,
    required this.onOpenFiles,
    required this.onOpenGroup,
    required this.onSaveGroupLayout,
    required this.onResetGroupLayout,
  });
  final ValueChanged<QuickConnectRequest> onQuickConnect;
  final AppController app;
  final Future<void> Function(WindowCombination) onOpenWindowCombination;
  final bool openingCombination;
  final Future<void> Function(GroupRecord) onOpenGroup,
      onSaveGroupLayout,
      onResetGroupLayout;
  final Future<void> Function(HostRecord, SshTransferProtocol) onOpenFiles;

  /// Home "Files": SSH Hosts only, without what only terminals use (adding
  /// Hosts, local shells, window sets, cloud windows, group connects, typed
  /// connect commands); a card opens [onOpenFiles] after asking SFTP or SCP.
  final bool files;
  final Widget? iosNavigator;
  final List<WorkspaceAction> homeActions;
  @override
  State<CloudHostsPage> createState() => _HostsPageState();
}

class _HostsPageState extends State<CloudHostsPage>
    with RemoteDirectoryListening<CloudHostsPage> {
  final Set<String> _connectingHosts = {};

  /// The account's devices and the tabs they share, kept current while Home
  /// is shown (design I24): their Hosts are listed first and tinted.
  @override
  RemoteDirectory? get listenedDirectory =>
      widget.files ? null : widget.app.remoteDirectory;
  final _homeSearch = TextEditingController();

  /// Other members' running windows of the Vault they were listed for.
  List<CloudSshJoinable> _joinable = const [];
  Object? _joinableScope;
  Object get _cloudScope => (
    app,
    app.api,
    app.session?.accountId,
    app.currentVaultId,
    app.vaultSelectionGeneration,
  );
  @override
  void dispose() {
    _homeSearch.dispose();
    super.dispose();
  }

  AppController get app => widget.app;

  Object? _catalogScope;

  void _refreshCatalogIfNeeded(bool mixed) {
    final scope = mixed
        ? (
            app.authScopeToken,
            app.vaults,
            app.currentVaultId,
            app.automaticSyncActive,
            app.automaticSyncActive ? app.lastSuccessfulSyncAt : null,
          )
        : null;
    if (_catalogScope == scope) return;
    _catalogScope = scope;
    if (!mixed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _catalogScope == scope && app.allHomeVaults) {
        unawaited(app.refreshHomeVaults());
      }
    });
  }

  Future<void> _refreshCatalog() async {
    try {
      final auth = app.authScopeToken;
      await runSyncFromUi(app);
      if (!mounted || !app.allHomeVaults || app.authScopeToken != auth) return;
      await app.refreshHomeVaults(manual: true);
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  Future<void> _selectSource(String? vaultId) async {
    try {
      await app.selectHomeVault(vaultId);
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  /// Resolve a card again against its own Vault before doing anything with
  /// credentials, editing records or opening a connection. A stale menu can
  /// never act on a different Vault's record with the same ID.
  Future<void> _inVault(
    VaultDescriptor vault,
    HostRecord displayed,
    Object auth,
    FutureOr<void> Function(HostRecord) action,
  ) async {
    bool live() =>
        mounted &&
        !app.workspaceLocked &&
        app.authScopeToken == auth &&
        app.stage == ClientStage.workspace &&
        app.allHomeVaults;
    if (!live()) return;
    try {
      final current = await app.resolveHomeHost(vault, displayed);
      if (current != null && live() && app.currentVaultId == vault.id) {
        await action(current);
      }
    } catch (error) {
      if (mounted && live()) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    }
  }

  /// Space around the page's content (the header and the cards together).
  static const _pagePadding = EdgeInsets.fromLTRB(16, 12, 16, 24);

  @override
  Widget build(BuildContext context) => HostActivityWatch(
    service: app.hostActivity,
    child: ListenableBuilder(
      listenable: Listenable.merge([
        HostSortController.instance,
        app.hostActivity,
      ]),
      builder: (context, _) =>
          widget.files || (!app.cloudSshAvailable && !app.sessionJoinAvailable)
          ? _buildHosts(context, const [])
          : CloudSshHostList(
              key: ValueKey(_cloudScope),
              app: app,
              builder: _buildHosts,
              onJoinable: (joinable) {
                if (!mounted) return;
                setState(() {
                  _joinable = joinable;
                  _joinableScope = _cloudScope;
                });
              },
            ),
    ),
  );

  Widget _buildHosts(
    BuildContext context,
    List<CloudSshSession> cloudSessions,
  ) {
    final mixed = !widget.files && app.allHomeVaults;
    _refreshCatalogIfNeeded(mixed);
    final auth = app.authScopeToken;
    final active = app.activeVault;
    if (active == null) return const SizedBox.shrink();
    final catalogs = mixed
        ? app.homeVaults.toList()
        : [
            (
              vault: active,
              hosts: app.hosts,
              groups: app.groups,
              sessions: const <CloudSshSession>[],
              joinable: const <CloudSshJoinable>[],
            ),
          ];
    final colors = mixed ? homeVaultColors(app) : const <String, Color>{};
    final source = Map<HostRecord, VaultDescriptor>.identity();
    final mixedHosts = <HostRecord>[];
    final labels = <String, Map<String, String>>{};
    final groupsByVault = <String, Map<String, GroupRecord>>{};
    final hostNames = <String, Map<String, String>>{};
    final scope = <String, String?>{};
    for (final catalog in catalogs) {
      final id = catalog.vault.id;
      scope[id] = app.hostSortScopeFor(id);
      labels[id] = hostSearchGroupLabels(catalog.groups);
      groupsByVault[id] = {for (final g in catalog.groups) g.id: g};
      hostNames[id] = {for (final h in catalog.hosts) h.id: h.name};
      if (mixed) {
        for (final host in catalog.hosts) {
          // Equal records can even share an instance (e.g. an imported copy).
          // Each displayed row still has one unambiguous source.
          final row = source.containsKey(host) ? host.copyWith() : host;
          mixedHosts.add(row);
          source[row] = catalog.vault;
        }
      }
    }
    VaultDescriptor origin(HostRecord h) => source[h] ?? active;
    String cardId(HostRecord h) => mixed ? '${origin(h).id}/${h.id}' : h.id;
    final selection = app.vaultSelectionToken;
    bool currentSelection() =>
        mounted &&
        !app.workspaceLocked &&
        app.authScopeToken == auth &&
        app.activeVault?.id == active.id &&
        app.vaultSelectionToken == selection;
    void run(HostRecord h, FutureOr<void> Function(HostRecord) action) {
      if (!currentSelection()) return;
      if (mixed) {
        final vault = source[h];
        if (vault != null) unawaited(_inVault(vault, h, auth, action));
      } else {
        action(h);
      }
    }

    final files = widget.files;
    // Every running-window lookup includes the Vault. A copied Host may
    // have exactly the same record ID in more than one Vault.
    (String, String) keyFor(HostRecord h) => (origin(h).id, h.id);
    final cloudWindows = <(String, String), List<CloudSshSession>>{};
    final joinable = <(String, String), List<CloudSshJoinable>>{};
    final deviceWindows = <(String, String), List<DeviceHostWindow>>{};
    final runningCloudHosts = <(String, String)>{};
    final selfDevice = (app.session?.deviceId ?? app.identity?.deviceId)
        ?.toLowerCase();
    if (!files) {
      for (final entry in catalogs) {
        final id = entry.vault.id;
        final current = id == active.id;
        for (final session in current ? cloudSessions : entry.sessions) {
          (cloudWindows[(id, session.hostId)] ??= []).add(session);
        }
        if (app.sessionJoinAvailable &&
            (!current || _joinableScope == _cloudScope)) {
          for (final window in current ? _joinable : entry.joinable) {
            (joinable[(id, window.hostId)] ??= []).add(window);
          }
        }
        final devices = deviceHostWindows(
          app.remoteDirectory.devices,
          vaultId: id,
          selfDeviceId: selfDevice,
          desktopAttach: app.remoteDesktopAttachOpener != null,
        );
        for (final windows in devices.entries) {
          final scoped = current
              ? windows.value
              : windows.value.where((w) => w.session.vaultId == id).toList();
          if (scoped.isNotEmpty) deviceWindows[(id, windows.key)] = scoped;
        }
      }
      runningCloudHosts.addAll(cloudWindows.keys);
      for (final tab in app.visibleTerminalTabs) {
        if (tab.cloudSession != null && !tab.cloudEnded && !tab.closed) {
          runningCloudHosts.add((
            tab.cloudVaultId ?? active.id,
            tab.cloudSession!.hostId,
          ));
        }
      }
    }
    final runningHosts = {
      ...runningCloudHosts,
      ...deviceWindows.keys,
      ...joinable.keys,
    };
    final canWrite = active.canWrite;
    final canAdd = mixed && app.homeFilter != VaultScopeFilter.all
        ? app.vaults.any(
            (v) =>
                v.canWrite &&
                v.status == 'active' &&
                app.homeIncludesVault(v.id),
          )
        : canWrite;
    final jumpHostRouteIssues = app.jumpHostRouteIssues;
    final hostGroupReferenceIssues = app.hostGroupReferenceIssues;
    final hostsNeedingGroupRepair =
        files || (mixed && !app.homeIncludesVault(active.id))
        ? const <HostRecord>[]
        : app.hostsNeedingGroupRepair;
    // Files need SSH: the files mode lists the Hosts that offer it, each as
    // its SSH view.
    final hosts = files
        ? sshHostViews(app.hosts)
        : mixed
        ? mixedHosts
        : app.hosts;
    // Hosts that share their address with a Host they could merge with.
    final mergeGroups = files || mixed || !canWrite
        ? const <SameAddressHostGroup>[]
        : mergeableHostGroups(app.hosts);
    final mergeableIds = {
      for (final group in mergeGroups)
        for (final host in group.hosts) host.id,
    };
    void connect(HostRecord host) {
      final key = keyFor(host);
      run(
        host,
        (saved) => _connect(
          saved,
          windows: cloudWindows[key] ?? const [],
          deviceWindows: deviceWindows[key] ?? const [],
          joinable: joinable[key] ?? const [],
        ),
      );
    }

    String? sourceDevice(HostRecord host) {
      final source = host.connectionSource;
      final id = source?.deviceId;
      if (source?.kind != HostConnectionSourceKind.device ||
          id == null ||
          id == selfDevice) {
        return null;
      }
      return app.remoteDirectory.device(id)?.name ??
          context.l10n.connectionSourceUnknownDevice;
    }

    final shareAvailable = _cloudShareAvailable(app);
    final putInVaultAvailable = _putInVaultAvailable(app);
    // Resolve actions once against the original catalog row, including
    // its Vault and running sessions. Both renderers use the same callbacks.
    CloudHostCard cardContent(
      HostRecord host, {
      bool compact = false,
      bool foldFavorite = true,
    }) {
      final vault = origin(host);
      final current = vault.id == active.id;
      final hostKey = keyFor(host);
      final canEdit = vault.canWrite && vault.status == 'active';
      return CloudHostCard(
        host: host,
        source: mixed
            ? (
                color: colors[vault.id],
                label: credentialVisibilityVaultMenuLabel(
                  context.l10n,
                  vault,
                  teamVaultDisplayName(app, vault.id),
                ),
              )
            : null,
        cloudRunning: runningCloudHosts.contains(hostKey),
        liveDevice: deviceWindows[hostKey]?.first.device.name,
        cloudPreferred:
            !files &&
            host.connectionSource == HostConnectionSource.server &&
            (host.protocol == HostProtocol.ssh
                ? current
                      ? app.canStartCloudSsh(host)
                      : app.cloudSshAvailable
                : app.serverSourceAvailable(host.protocol)),
        protocolBadges: !files,
        sourceDevice: sourceDevice(host),
        compact: compact,
        foldFavorite: foldFavorite,
        canWrite: canEdit,
        group: groupsByVault[vault.id]?[host.groupId],
        groupReferenceIssue: current ? hostGroupReferenceIssues[host.id] : null,
        jumpHostName: host.jumpHostId == null
            ? null
            : hostNames[vault.id]?[host.jumpHostId] ??
                  context.l10n.unavailableJumpHost,
        jumpHostRouteIssue: current ? jumpHostRouteIssues[host.id] : null,
        onConnect: () => connect(host),
        onConnectNew:
            !files &&
                (deviceWindows.containsKey(hostKey) ||
                    joinable.containsKey(hostKey) ||
                    (cloudWindows.containsKey(hostKey) &&
                        host.prefersCloudSsh != false))
            ? () => run(host, (h) => _connect(h, fresh: true))
            : null,
        onConnectViaCloud:
            current &&
                host.supports(HostProtocol.ssh) &&
                app.canStartCloudSsh(host.forProtocol(HostProtocol.ssh))
            ? () => run(
                host,
                (h) =>
                    _connect(h.forProtocol(HostProtocol.ssh), viaCloud: true),
              )
            : null,
        onOpenWith: files
            ? null
            : (protocol) => protocol == host.protocol
                  ? connect(host)
                  : run(host, (h) => _openHostWith(h, protocol)),
        onTap: files ? () => _chooseFiles(host) : null,
        onSftp: () =>
            run(host, (h) => _openHostFiles(h.forProtocol(HostProtocol.ssh))),
        onScp: () => run(
          host,
          (h) => _openHostFiles(
            h.forProtocol(HostProtocol.ssh),
            SshTransferProtocol.scp,
          ),
        ),
        onEdit: () => run(host, (h) => _editHost(context, h)),
        onDelete: () => run(host, (h) => _deleteHost(context, h)),
        onMerge: mergeableIds.contains(host.id)
            ? () => run(host, (h) => _mergeHosts(context, focusHostId: h.id))
            : null,
        onFavorite: () => run(
          host,
          (h) => app.saveHostFromEditor(
            original: h.canonical,
            edited: h.canonical.copyWith(isFavorite: !h.isFavorite),
          ),
        ),
        onAttachments: () => run(
          host,
          (h) => showHostAttachmentsDialog(context, app: app, host: h),
        ),
        activity: current
            ? HostActivitySign(
                hostId: host.id,
                people: app.hostActivity.othersOn(host.id),
                maintenance: app.hostActivity.maintenanceOn(host.id),
              )
            : null,
        activityRows: current
            ? (context) => hostActivityRows(context, app.hostActivity, host.id)
            : null,
        onMaintenance: current && canEdit && app.hostActivity.available
            ? () => run(host, (h) => showHostMaintenanceDialog(context, app, h))
            : null,
        onHistory: app.recordHistorySupported
            ? () => run(
                host,
                (h) => showRecordHistoryDialog(
                  context,
                  app: app,
                  recordId: h.id,
                  recordName: h.name,
                ),
              )
            : null,
        onShare: shareAvailable
            ? () => run(
                host,
                (h) => showCloudShareDialog(context, app: app, host: h),
              )
            : null,
        onPutInVault: putInVaultAvailable
            ? () => run(
                host,
                (h) => showPutHostsInVaultDialog(context, app: app, hosts: [h]),
              )
            : null,
      );
    }

    Widget protect(HostRecord host, Widget content, {Key? key}) {
      // MCP policies are resolved in the selected Vault only.
      return origin(host).id == active.id
          ? McpUiScope.host(host.id, key: key, child: content)
          : McpUiProtected(key: key, child: content);
    }

    if (isIosPhone(context)) {
      final live = {
        for (final tab in app.visibleTerminalTabs)
          if (!tab.closed &&
              tab.host != null &&
              (tab.state == 'connected' || tab.state == 'connecting'))
            (tab.cloudVaultId ?? active.id, tab.host!.id),
        ...runningHosts,
      };
      final iosCards = Map<HostRecord, CloudHostCard>.identity();
      CloudHostCard item(HostRecord host) =>
          iosCards.putIfAbsent(host, () => cardContent(host));
      final editable = !mixed && active.canWrite && active.status == 'active';
      return IosWorkspaceScope(
        data: IosWorkspaceData(
          hosts: hosts,
          groups: mixed ? const [] : app.groups,
          hostKeyPrefix: 'cloud',
          hostSortScope: app.hostSortScope,
          hostSortScopeFor: mixed ? (h) => scope[origin(h).id] : null,
          hostGroupLabel: mixed
              ? (h) => (labels[origin(h).id]?[h.groupId])
              : null,
          prioritizeHost: runningHosts.isEmpty
              ? null
              : (h) => runningHosts.contains(keyFor(h)),
          search: _homeSearch,
          refresh: _refreshCatalog,
          quickConnect: widget.onQuickConnect,
          showHosts: () => app.showWorkspacePage(WorkspacePage.hosts),
          connect: connect,
          edit: (h) {
            if (item(h).canWrite) item(h).onEdit();
          },
          delete: (h) {
            if (item(h).canWrite) item(h).onDelete();
          },
          hostActions: (h) => item(h).actions(context),
          hostRowBuilder: (host, onTap) => protect(
            host,
            _iosHostRow(
              context,
              item(host),
              live.contains(keyFor(host)),
              onTap,
            ),
            key: ValueKey(cardId(host)),
          ),
          openHostFiles: (host, protocol) {
            if (currentSelection()) unawaited(_openHostFiles(host, protocol));
          },
          connectGroup: (group) {
            if (currentSelection()) unawaited(widget.onOpenGroup(group));
          },
          editGroup: editable
              ? (group) {
                  if (currentSelection()) unawaited(_editGroup(context, group));
                }
              : null,
          deleteGroup: editable
              ? (group) {
                  if (currentSelection()) unawaited(_deleteIosGroup(group));
                }
              : null,
          groupActions: (group) =>
              _iosGroupActions(context, group, editable, currentSelection),
          addMenu: _iosAddMenu(
            context,
            canAdd: canAdd && (mixed || active.status == 'active'),
            current: currentSelection,
          ),
          moreMenu: _iosMoreMenu(context, mergeable: mergeGroups.isNotEmpty),
          hostHeader: files
              ? null
              : _iosHostHeader(
                  context,
                  active: active,
                  mixed: mixed,
                  needsRepair: hostsNeedingGroupRepair,
                  current: currentSelection,
                ),
        ),
        child:
            widget.iosNavigator ??
            CupertinoTabView(builder: (_) => IosHostsTab(files: files)),
      );
    }
    final query = _homeSearch.text.trim().toLowerCase();

    QuickConnectRequest? command;
    if (!files) {
      try {
        command = QuickConnectRequest.parse(_homeSearch.text);
      } on FormatException {
        // HostSearchField displays syntax guidance while typing.
      }
    }
    var visible = HostSortController.instance.sorted(
      hosts
          .where(
            (host) => command != null
                ? quickConnectHostViews(command, [host]).isNotEmpty
                : '${host.name} ${host.address} ${host.endpoints.map((e) => e.username).join(' ')} ${host.tags.join(' ')} ${labels[origin(host).id]?[host.groupId] ?? ''}'
                      .toLowerCase()
                      .contains(query),
          )
          .toList(),
      scope: app.hostSortScope,
      scopeFor: mixed ? (h) => scope[origin(h).id] : null,
    );
    if (runningHosts.isNotEmpty) {
      bool running(HostRecord h) => runningHosts.contains(keyFor(h));
      visible = [
        ...visible.where(running),
        ...visible.where((h) => !running(h)),
      ];
    }
    // Where each card is now, so a card keeps its element (hover, ink, an
    // open menu) when the list is filtered or sorted again.
    final cardIndex = <String, int>{
      for (var index = 0; index < visible.length; index++)
        cardId(visible[index]): index,
    };
    // Host IDs are unique. Should a snapshot ever repeat one, the cards go
    // without keys rather than with duplicate ones.
    final keyedCards = cardIndex.length == visible.length;
    int? findCard(Key key) =>
        key is ValueKey<String> ? cardIndex[key.value] : null;
    final search = HostSearchField(
      fieldKey: ValueKey(files ? 'cloud_files_search' : 'cloud_home_search'),
      controller: _homeSearch,
      captureTyping: true,
      quickConnect: !files,
      hintText: files ? context.l10n.filesSearchHint : null,
      onChanged: (_) => setState(() {}),
      onConnect: widget.onQuickConnect,
      onSearchSubmitted: visible.isEmpty
          ? null
          : files
          ? () => _chooseFiles(visible.first)
          : () => connect(visible.first),
    );
    final merge = mergeGroups.isEmpty
        ? null
        : () => unawaited(_mergeHosts(context));
    // A single sliver keeps search mounted when the header scrolls away.
    final header = SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (files)
            HomeSearchRow(search: search, onMergeSameAddress: merge)
          else ...[
            HomeAddSharingRow(
              search: search,
              onMergeSameAddress: merge,
              hasVaultPicker: app.canMixHomeVaults,
              idPrefix: 'cloud',
              canAddHosts: canAdd,
              onAddHost: (protocol) =>
                  showCloudHostEditor(context, app, initialProtocol: protocol),
              onLaunchShell: (launch) async {
                try {
                  await app.openLocalShellTab(launch: launch);
                } catch (error) {
                  if (context.mounted) {
                    showWorkspaceNotice(
                      context,
                      app.friendlyError(error),
                      error: true,
                    );
                  }
                }
              },
              onSerialConsole: widget.onQuickConnect,
              sharing: HomeVaultControls(
                app: app,
                onSelect: _selectSource,
                sharing: mixed
                    ? HomeCatalogActions(
                        count: hosts.length,
                        onMembers: () => manageVaultMembers(context, app),
                        onRefresh: app.homeVaultsLoading
                            ? null
                            : _refreshCatalog,
                      )
                    : CloudHomeSharingStatus(
                        key: ValueKey(
                          'cloud-home-sharing-${app.currentVaultId}',
                        ),
                        app: app,
                        onOpenDetails: () =>
                            unawaited(manageVaultMembers(context, app)),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            if (app.syncDisplayStatus == 'offline')
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_off_outlined,
                      color: context.palette.orange,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Flexible(child: Text(context.l10n.offline)),
                  ],
                ),
              )
            else if (mixed && app.visibleHomeVaultsLoading)
              const LinearProgressIndicator(minHeight: 2),
            if (mixed && app.homeVaultFailures.any(app.homeIncludesVault))
              Text(
                '${context.l10n.requestFailed} · ${app.homeVaultFailures.where(app.homeIncludesVault).map(app.vaultNameFor).join(', ')}',
                style: TextStyle(color: context.palette.orange),
              ),
            if (!mixed)
              WindowCombinationsStrip(
                key: ValueKey('cloud-combinations-${app.currentVaultId}'),
                canRemove: app.activeVault?.canWrite == true,
                load: () async => app.windowCombinations,
                open: widget.onOpenWindowCombination,
                busy: widget.openingCombination,
                remove: (recipe) async {
                  await app.saveWindowCombinations(
                    app.windowCombinations
                        .where((r) => r.id != recipe.id)
                        .toList(),
                  );
                },
              ),
          ],
          if (hostsNeedingGroupRepair.isNotEmpty) ...[
            Card(
              key: const ValueKey('host_group_reference_repair_warning'),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.warning_amber_rounded),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.l10n.hostsReferenceUnavailableGroups(
                              hostsNeedingGroupRepair.length,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        key: const ValueKey(
                          'host_group_reference_repair_action',
                        ),
                        onPressed: canWrite
                            ? () => _editHost(
                                context,
                                hostsNeedingGroupRepair.first,
                              )
                            : null,
                        child: Text(context.l10n.repairAHost),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (app.groups.isNotEmpty && !files && !mixed) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final group in app.groups)
                  DecoratedBox(
                    key: ValueKey('cloud_group_tile_${group.id}'),
                    decoration: BoxDecoration(
                      color: context.palette.groupFill(group.color),
                      borderRadius: BorderRadius.circular(
                        AppDensity.of(context).radiusMd,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Long group names ellipsize instead of overflowing
                        // narrow Home layouts.
                        Flexible(
                          child: Tooltip(
                            message: context.l10n.connectEverySshHostInThe,
                            child: TextButton.icon(
                              key: ValueKey('cloud_group_connect_${group.id}'),
                              onPressed: () =>
                                  unawaited(widget.onOpenGroup(group)),
                              style: TextButton.styleFrom(
                                foregroundColor: context.palette.text,
                              ),
                              icon: Icon(
                                Icons.folder_open_outlined,
                                color: context.palette.groupForeground(
                                  group.color,
                                  context.palette.groupFill(group.color),
                                ),
                                size: 17,
                              ),
                              label: Text(
                                '${group.name} · ${GroupSessionLayout.groupHosts(group, app.groups, sshHostViews(app.hosts)).length}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                        WorkspaceOverflowMenu(
                          actions: [
                            WorkspaceAction(
                              'cloud-group-save-layout-${group.id}',
                              context.l10n.saveCurrentWindowLayout,
                              Icons.dashboard_customize_outlined,
                              () => widget.onSaveGroupLayout(group),
                              enabled: canWrite,
                            ),
                            WorkspaceAction(
                              'cloud-group-reset-layout-${group.id}',
                              context.l10n.resetLayout,
                              Icons.restart_alt,
                              () => widget.onResetGroupLayout(group),
                              enabled: canWrite,
                            ),
                            WorkspaceAction(
                              'cloud-group-edit-${group.id}',
                              context.l10n.editGroup,
                              Icons.edit_outlined,
                              () => _editGroup(context, group),
                              enabled: canWrite,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 15),
          if (visible.isEmpty && files && hosts.isEmpty)
            WorkspaceEmptyState(
              key: const ValueKey('cloud_files_no_ssh_hosts'),
              icon: Icons.folder_open_outlined,
              title: context.l10n.filesNoSshHosts,
              body: context.l10n.filesNoSshHostsBody,
              action: FilledButton.icon(
                key: const ValueKey('cloud_files_show_hosts'),
                onPressed: () => app.showWorkspacePage(WorkspacePage.hosts),
                icon: const Icon(Icons.dns_outlined),
                label: Text(context.l10n.hosts),
              ),
            )
          else if (visible.isEmpty && !(mixed && app.visibleHomeVaultsLoading))
            WorkspaceEmptyState(
              icon: Icons.dns_outlined,
              title: hosts.isEmpty
                  ? context.l10n.noHostsSavedYet
                  : context.l10n.noMatchingHosts2,
              action: hosts.isEmpty
                  ? FilledButton.icon(
                      onPressed: canAdd ? () => _editHost(context) : null,
                      icon: const Icon(Icons.add),
                      label: Text(context.l10n.addYourFirstHost),
                    )
                  : null,
            ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, viewport) {
        // The width the cards get: the page inside its padding.
        final width = math.max(
          0.0,
          viewport.maxWidth - _pagePadding.horizontal,
        );
        final compact = width < 360;
        final metrics = HostCardMetrics.of(context);
        final foldFavorite = metrics.foldsFavorite(
          compact ? width : metrics.tileWidth(width),
        );
        // A GridView pads itself with the safe-area insets along its scroll
        // axis; the grid keeps them now that it is a sliver of the page.
        final safeArea = MediaQuery.paddingOf(context);
        Key? cardKey(HostRecord host) =>
            keyedCards ? ValueKey<String>(cardId(host)) : null;
        // Runs for the cards near the viewport only (the delegates below
        // build on demand): keep it free of scans over the Vault.
        Widget card(HostRecord host, {Key? key}) {
          final content = cardContent(
            host,
            compact: compact,
            foldFavorite: foldFavorite,
          );
          return protect(host, content, key: key);
        }

        // One lazy scroll view for the whole page: only the cards near the
        // viewport are built, laid out and rebuilt, however many Hosts the
        // Vault has.
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: visible.isEmpty
                  ? _pagePadding
                  : _pagePadding.copyWith(bottom: 0),
              sliver: header,
            ),
            if (visible.isNotEmpty)
              SliverPadding(
                padding: compact
                    ? _pagePadding.copyWith(top: 0)
                    : _pagePadding.copyWith(
                        top: safeArea.top,
                        bottom: _pagePadding.bottom + safeArea.bottom,
                      ),
                sliver: compact
                    // One card per row, each followed by the card spacing.
                    ? SliverFixedExtentList(
                        key: ValueKey(
                          files ? 'cloud_files_list' : 'cloud_host_list',
                        ),
                        itemExtent:
                            metrics.extent(withMeta: false) +
                            HostCardMetrics.spacing,
                        delegate: SliverChildBuilderDelegate(
                          (_, index) => Padding(
                            key: cardKey(visible[index]),
                            padding: const EdgeInsets.only(
                              bottom: HostCardMetrics.spacing,
                            ),
                            child: card(visible[index]),
                          ),
                          childCount: visible.length,
                          findChildIndexCallback: keyedCards ? findCard : null,
                        ),
                      )
                    : SliverGrid(
                        key: ValueKey(
                          files ? 'cloud_files_grid' : 'cloud_host_grid',
                        ),
                        gridDelegate: metrics.gridDelegate(width),
                        delegate: SliverChildBuilderDelegate(
                          (_, index) => card(
                            visible[index],
                            key: cardKey(visible[index]),
                          ),
                          childCount: visible.length,
                          findChildIndexCallback: keyedCards ? findCard : null,
                        ),
                      ),
              ),
          ],
        );
      },
    );
  }

  /// Connects [host]. A running window of it is re-entered instead: a
  /// Server Sync window ([windows], unless the Host connects locally) or a
  /// tab another device shares ([deviceWindows]); several offer a chooser.
  /// [fresh] always opens a new connection.
  Future<void> _connect(
    HostRecord host, {
    bool viaCloud = false,
    bool fresh = false,
    List<CloudSshSession> windows = const [],
    List<DeviceHostWindow> deviceWindows = const [],
    List<CloudSshJoinable> joinable = const [],
  }) async {
    if (!_connectingHosts.add(host.id)) return;
    final vault = app.currentVaultId, account = app.session?.accountId;
    final api = app.api, generation = app.vaultSelectionGeneration;
    try {
      if (viaCloud) {
        // The explicit action keeps today's meaning: this Host connects
        // through the server from now on, and the click acknowledges it.
        await app.setHostConnectionSource(host, HostConnectionSource.server);
        if (!mounted ||
            app.workspaceLocked ||
            app.currentVaultId != vault ||
            app.session?.accountId != account ||
            !identical(app.api, api) ||
            app.vaultSelectionGeneration != generation) {
          return;
        }
        await app.openServerSyncTab(host);
      } else if (!fresh &&
          (deviceWindows.isNotEmpty ||
              joinable.isNotEmpty ||
              (windows.isNotEmpty && host.prefersCloudSsh != false))) {
        await openRunningCloudSshHost(
          context,
          app,
          host,
          host.prefersCloudSsh != false ? windows : const [],
          deviceWindows: deviceWindows,
          joinable: joinable,
        );
      } else {
        await connectHostWithSource(context, app, host);
      }
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  /// Opens [host] with [protocol] ("Open with", a protocol badge): a new
  /// connection to that protocol of the Host.
  Future<void> _openHostWith(HostRecord host, HostProtocol protocol) async {
    final view = host.canonical.tryForProtocol(protocol);
    if (view == null || !_connectingHosts.add(host.id)) return;
    try {
      await app.openTerminalTab(view);
    } catch (error) {
      if (mounted) {
        showWorkspaceNotice(context, app.friendlyError(error), error: true);
      }
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  /// "Merge hosts with the same address" (all of them, or the address of
  /// [focusHostId]).
  Future<void> _mergeHosts(BuildContext context, {String? focusHostId}) =>
      mergeCloudHosts(context, app, focusHostId: focusHostId);

  /// Files mode: asks SFTP or SCP for [host], then opens its files.
  Future<void> _chooseFiles(HostRecord host) async {
    if (_connectingHosts.contains(host.id)) return;
    final ssh = host.tryForProtocol(HostProtocol.ssh);
    if (ssh == null) return;
    host = ssh;
    final vaultId = app.currentVaultId;
    final protocol = await chooseFileEngine(context, host);
    if (protocol == null ||
        !mounted ||
        app.workspaceLocked ||
        app.currentVaultId != vaultId) {
      return;
    }
    await _openHostFiles(host, protocol);
  }

  Future<void> _openHostFiles(
    HostRecord host, [
    SshTransferProtocol protocol = SshTransferProtocol.sftp,
  ]) async {
    if (!_connectingHosts.add(host.id)) return;
    final routeContext = DialogFrames.stableContextOf(context);
    try {
      await widget.onOpenFiles(host, protocol);
    } catch (error) {
      if (routeContext.mounted) {
        showWorkspaceNotice(
          routeContext,
          app.friendlyError(error),
          error: true,
        );
      }
    } finally {
      _connectingHosts.remove(host.id);
    }
  }

  bool _putInVaultAvailable(AppController app) {
    final service = CloudAccessService(app);
    return service.transferTargets.isNotEmpty || service.organizationsAvailable;
  }

  bool _cloudShareAvailable(AppController app) {
    final service = CloudAccessService(app);
    return service.linksAvailable || service.organizationsAvailable;
  }

  Future<void> _editHost(BuildContext context, [HostRecord? existing]) =>
      showCloudHostEditor(context, app, existing: existing);

  Future<void> _editGroup(BuildContext context, [GroupRecord? existing]) async {
    if (isIosPhone(context)) {
      await showIosFormSheet<void>(
        context,
        builder: (_) => ServerGroupEditorDialog(
          app: app,
          existing: existing,
          iosSheet: true,
        ),
      );
      return;
    }
    await showAppDialog<void>(
      context: context,
      builder: (context) =>
          ServerGroupEditorDialog(app: app, existing: existing),
    );
  }

  Future<void> _deleteHost(BuildContext context, HostRecord host) async {
    final selection = app.vaultSelectionToken;
    final auth = app.authScopeToken;
    final ok = isIosPhone(context)
        ? await showIosDestructiveConfirm(
            context,
            title: context.l10n.deleteThisItem,
            message: context.l10n.hostsDeleteConfirmBody(host.name),
            action: context.l10n.delete2,
          )
        : await confirmRecordDeletion(context, host.name);
    if (ok != true ||
        !mounted ||
        app.workspaceLocked ||
        app.vaultSelectionToken != selection ||
        app.authScopeToken != auth) {
      return;
    }
    await app.deleteHost(host);
  }
}
