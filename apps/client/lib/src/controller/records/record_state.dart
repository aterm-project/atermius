import 'package:flutter/foundation.dart';

import '../../../admin/admin_session.dart';
import '../../../api/api_client.dart';
import '../../../domain/host_references.dart' as host_graph;
import '../../../domain/known_host.dart';
import '../../../domain/models.dart';
import '../../../domain/shell_history_record.dart';
import '../../../domain/vault_preference.dart';
import '../../../domain/vault_wallpaper.dart';
import '../../../domain/workspace_layout.dart';
import '../../../workspace/open_workspace_sync.dart';
import '../../../workspace/preference_state.dart';
import '../../../workspace/workspace_catalog.dart';

/// The records visible in the selected Vault and their local revisions.
mixin RecordState on AdminSession {
  VaultDescriptor? get activeVault;

  @protected
  final Map<String, String> revisionIds = {};

  final Set<String> pendingKnownHostRecordIds = {};

  final List<HostRecord> hosts = [];

  final List<CredentialRecord> credentials = [];

  final List<GroupRecord> groups = [];

  final List<SnippetRecord> snippets = [];

  final List<ShellHistoryRecord> shellHistoryRecords = [];

  @protected
  late final workspaceCatalog = WorkspaceCatalog(
    vaultId: () => activeVault?.id,
    host: (id) => hosts.where((item) => item.id == id).firstOrNull,
  );

  List<WorkspaceRecord> get savedWorkspaces => workspaceCatalog.records;

  @protected
  final openWorkspaceSync = OpenWorkspaceSync();

  /// The Vault whose records are in the lists above; null until they are.
  String? vaultRecordsLoadedFor;

  final List<KnownHostRecord> knownHosts = [];

  @protected
  final preferenceState = WorkspacePreferences();

  List<VaultPreferenceRecord> get preferences => preferenceState.records;

  /// Account wallpaper records of the active Vault (normally at most one).
  final List<VaultWallpaperRecord> wallpaperRecords = [];

  String? get preferenceError => preferenceState.error;

  set preferenceError(String? value) => preferenceState.error = value;

  @protected
  bool defaultWorkspaceAppliedForVault = false;

  @protected
  int recordsLoadGeneration = 0;

  @protected
  final Map<String, String> routeIssuesByHost = {};

  @protected
  final Map<String, String> referenceIssuesByHost = {};

  @protected
  final Set<String> unavailableGroupIds = {};

  /// Hosts whose decrypted Jump Host chain cannot be followed safely.
  ///
  /// The diagnostic is derived from the current in-memory Vault snapshot. It
  /// never changes the encrypted records, so each device can display and repair
  /// the same malformed route independently.
  Map<String, String> get jumpHostRouteIssues {
    rebuildJumpHostRouteIssues();
    return Map.unmodifiable(routeIssuesByHost);
  }

  String? jumpHostRouteIssueForHost(String hostId) =>
      jumpHostRouteIssues[hostId];

  int get jumpHostRouteIssueCount => jumpHostRouteIssues.length;

  /// Hosts whose saved Group reference does not resolve in the latest
  /// complete, decrypted Vault projection. This is a diagnostic only: it
  /// never rewrites the encrypted Host record or its sync outbox entry.
  Map<String, String> get hostGroupReferenceIssues =>
      Map.unmodifiable(referenceIssuesByHost);

  String? hostGroupReferenceIssueForHost(String hostId) =>
      referenceIssuesByHost[hostId];

  int get hostGroupReferenceIssueCount => referenceIssuesByHost.length;

  List<HostRecord> get hostsNeedingGroupRepair => List.unmodifiable(
    hosts.where((host) => referenceIssuesByHost.containsKey(host.id)),
  );

  HostRecord? selectedHost;

  @protected
  void rebuildJumpHostRouteIssues() {
    final hostsById = <String, HostRecord>{
      for (final host in hosts) host.id: host,
    };
    final nextIssues = <String, String>{};
    for (final source in hosts) {
      final issue = host_graph.jumpHostIssue(source, hostsById);
      if (issue != null) nextIssues[source.id] = issue;
    }
    routeIssuesByHost
      ..clear()
      ..addAll(nextIssues);
  }

  @protected
  void rebuildHostGroupReferenceIssues() {
    final activeGroupIds = groups.map((group) => group.id).toSet();
    final nextIssues = <String, String>{};
    for (final host in hosts) {
      final groupId = host.groupId;
      if (groupId != null &&
          !activeGroupIds.contains(groupId) &&
          !unavailableGroupIds.contains(groupId)) {
        nextIssues[host.id] =
            'Host references unavailable Group $groupId. Choose No group or a current Group to repair it.';
      }
    }
    referenceIssuesByHost
      ..clear()
      ..addAll(nextIssues);
  }
}
