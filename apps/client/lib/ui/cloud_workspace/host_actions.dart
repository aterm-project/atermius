import 'dart:async';

import 'package:flutter/material.dart';

import '../../app_controller.dart';
import '../../domain/host_merge.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../cloud_ssh.dart';
import '../multi_protocol_dialogs.dart';
import '../vault_record_editors.dart';
import '../workspace_widgets.dart';

/// Connects [host] like [connectHostWithSource]. A view of a protocol other
/// than the Host's default ("Open with RDP", a quick connect for one
/// protocol) opens that protocol directly.
Future<void> connectHostView(
  BuildContext context,
  AppController app,
  HostRecord host,
) => host.isProtocolView
    ? app.openTerminalTab(host)
    : connectHostWithSource(context, app, host);

/// Editor entry for the saved Host behind a session, offered wherever the
/// session shows its connection (failed-connection surface, connection
/// properties). Null when [host] is not a saved Host of a writable Vault.
/// After a save, [retryTabId] (still on its initial-connection surface)
/// connects again with the edited Host.
VoidCallback? sessionHostEditAction(
  BuildContext context,
  AppController app,
  HostRecord? host, {
  String? retryTabId,
}) {
  if (host == null ||
      app.activeVault?.canWrite != true ||
      app.hosts.every((item) => item.id != host.id)) {
    return null;
  }
  return () => unawaited(() async {
    // The editor opens on the protocol the session uses.
    final stored = app.hosts.where((item) => item.id == host.id).firstOrNull;
    final latest = stored?.tryForProtocol(host.protocol) ?? stored;
    if (latest == null || !context.mounted) return;
    final saved = await showCloudHostEditor(
      context,
      app,
      existing: latest,
      allowSaveAndConnect: retryTabId == null,
    );
    if (!saved || retryTabId == null) return;
    // An attempt still loading was prepared with the Host as it was: stop it
    // and connect with what was just saved.
    if (app.terminalTabFor(retryTabId)?.connectProgress.isLoading == true) {
      await app.cancelTerminalConnect(retryTabId);
    }
    if (app.canRetryTerminalConnect(retryTabId)) {
      await app.retryTerminalConnect(retryTabId);
    }
  }());
}

/// Merges saved Hosts that share an address into one multi-protocol Host
/// ([showMergeHostsDialog]): saves the merged Host, points the Hosts that
/// jumped through a merged one at it, then moves the merged ones to the
/// recycle bin. [focusHostId] offers only that Host's address.
Future<void> mergeCloudHosts(
  BuildContext context,
  AppController app, {
  String? focusHostId,
}) async {
  final vaultId = app.activeVault?.id, accountId = app.session?.accountId;
  final api = app.api, generation = app.vaultSelectionGeneration;
  bool current() =>
      context.mounted &&
      app.activeVault?.id == vaultId &&
      app.session?.accountId == accountId &&
      identical(app.api, api) &&
      app.vaultSelectionGeneration == generation;
  if (app.activeVault?.canWrite != true) return;
  final snapshot = List<HostRecord>.of(app.hosts);
  final plan = await showMergeHostsDialog(
    context,
    hosts: snapshot,
    focusHostId: focusHostId,
  );
  if (plan == null || !plan.canMerge || !current()) return;
  try {
    final original = snapshot.firstWhere((host) => host.id == plan.merged.id);
    await app.saveHostFromEditor(
      original: original.canonical,
      edited: plan.merged,
    );
    final absorbedIds = {for (final host in plan.absorbed) host.id};
    for (final edited in repointJumpHosts(
      app.hosts,
      absorbedIds,
      plan.merged.id,
    )) {
      if (!current()) return;
      final latest = app.hosts
          .where((host) => host.id == edited.id)
          .firstOrNull;
      if (latest == null) continue;
      await app.saveHostFromEditor(original: latest.canonical, edited: edited);
    }
    for (final absorbed in plan.absorbed) {
      if (!current()) return;
      final latest = app.hosts
          .where((host) => host.id == absorbed.id)
          .firstOrNull;
      if (latest != null) await app.deleteHost(latest);
    }
    if (context.mounted) {
      showWorkspaceNotice(
        context,
        context.l10n.mpUiMergedNotice(plan.merged.name),
      );
    }
  } catch (error) {
    if (context.mounted) {
      showWorkspaceNotice(context, app.friendlyError(error), error: true);
    }
  }
}
