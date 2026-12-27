import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../console/local_console.dart';
import '../../../domain/connection_source.dart';
import '../../../domain/host_credential.dart';
import '../../../domain/models.dart';
import '../../../remote_access/egress/source_router.dart';
import '../../../ssh/ssh_route.dart';
import '../../../ssh/ssh_service.dart';
import '../../../terminal/terminal_tab_session.dart';

/// Opens a tab with its already reviewed routing decision.
abstract interface class TerminalLaunch {
  @protected
  Future<void> connectTerminalTab(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
    bool remoteSpawn = true,
  });
}

/// Connects an existing desktop tab or registers the new one before dialing.
abstract interface class DesktopLaunch {
  @protected
  Future<void> openDesktopTab(
    HostRecord host, {
    void Function(String)? onTabOpened,
    TerminalTabSession? reuseTab,
    bool userStarted = true,
    bool activate = true,
    RemoteSourcePlan? sourcePlan,
    HostConnectionSource? sourceOverride,
  });
}

/// A local PTY or serial connection, including background creation.
abstract interface class ConsoleLaunch {
  @protected
  Future<String?> connectConsoleTab({
    LocalShellLaunch? shell,
    String? serialPort,
    int baudRate = 115200,
    TerminalTabSession? reuseTab,
    bool activate = true,
    LocalConsole Function()? consoleOpener,
  });
}

/// Routes an initial open or a retry through its original workspace.
abstract interface class SourceLaunch {
  @internal
  Future<void> openHostBySource(
    HostRecord host, {
    String? expectedVaultId,
    void Function(String tabId)? onTabOpened,
    bool userStarted = true,
    bool activate = true,
    HostConnectionSource? sourceOverride,
    bool allowServerSync = true,
    TerminalTabSession? reuseTab,
    bool Function()? retryCurrent,
    bool remoteSpawn = true,
  });
}

/// Records a disconnect without taking ownership of a new attempt.
abstract interface class ReconnectFeedback {
  @protected
  void noteReconnectFailure(
    TerminalTabSession tab,
    String message, {
    required bool remoteRefusal,
  });
}

/// Resolves the host override and inherited credential as a single result.
abstract interface class HostCredentials {
  HostCredentialResolution resolveHostCredential({
    required String? groupId,
    required String? hostCredentialId,
    HostRecord? host,
  });
}

/// Resolves each jump host in the order used for a connection.
abstract interface class SshHops {
  @protected
  List<ResolvedSshHop> resolveJumpHostConnection(
    HostRecord host, {
    String? temporaryJumpHostId,
  });
}

/// Authorized source and socket policy shared by SSH and desktop connections.
abstract interface class EgressRouting {
  @protected
  RemoteSourcePlan? checkedSourcePlan(
    HostRecord host, {
    TerminalTabSession? reuseTab,
    HostConnectionSource? sourceOverride,
    void Function(String tabId)? onTabOpened,
    bool activate = true,
  });
  @protected
  bool? sshUseRelay(RemoteSourcePlan plan);
  @protected
  SshDirectSocketConnector? sourceSocketConnector(
    RemoteSourcePlan plan, {
    required String? tabId,
    required String protocol,
    Future<void>? cancel,
  });
}
