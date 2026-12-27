import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../crypto/jcs.dart';
import '../domain/workspace_layout.dart';
import '../l10n/l10n.dart';
import '../ssh/ssh_service.dart';
import '../ssh/tmux_service.dart';
import '../terminal/terminal_output_coalescer.dart';
import '../terminal/terminal_tab_session.dart';
import 'workspace_catalog.dart';
import 'workspace_panes.dart';
import 'workspace_ssh_binding.dart';

typedef _Context = ({
  WorkspacePaneKey key,
  String hostId,
  TerminalTabSession tab,
  SshConnection connection,
});

/// Owns explicit Start/Resume actions and the attached PTY for each tab.
/// Neither layout restore nor an ordinary connect starts remote work here.
class WorkspaceTmux {
  WorkspaceTmux({
    required this.panes,
    required this.binding,
    required this.service,
    required this.save,
    required this.connectionEnded,
    required this.notice,
    required this.setError,
    required this.changed,
  });

  final WorkspacePanes panes;
  WorkspaceCatalog get _catalog => panes.catalog;
  final WorkspaceSshBinding binding;
  final TmuxService service;
  final Future<void> Function(
    WorkspaceRecord record, {
    void Function()? onLocalCommit,
  })
  save;
  final void Function(
    TerminalTabSession tab,
    SshConnection connection, {
    Object? error,
  })
  connectionEnded;
  final void Function(String) notice;
  final void Function(String) setError;
  final void Function() changed;

  final _handles = <String, TmuxAttachHandle>{};
  final _operations = <String, SshExecCancellation>{};
  final _busy = <WorkspacePaneKey>{};

  bool busy(String workspaceId, String paneId) => _busy.contains((
    vaultId: _catalog.vaultId(),
    workspaceId: workspaceId,
    paneId: paneId,
  ));

  bool attached(String workspaceId, String paneId) =>
      _handles.containsKey(panes.terminalTab(workspaceId, paneId)?.id);

  /// Let the terminal owner cancel the output subscription before closing
  /// the returned channel when it tears down all tab resources.
  TmuxAttachHandle? detach(String tabId) {
    _operations.remove(tabId)?.cancel();
    return _handles.remove(tabId);
  }

  bool input(String? tabId, String input) {
    final handle = _handles[tabId];
    if (handle == null) return false;
    final bytes = Uint8List.fromList(utf8.encode(input));
    unawaited(
      handle
          .input(bytes)
          .whenComplete(() => bytes.fillRange(0, bytes.length, 0))
          .catchError((Object _) {}),
    );
    return true;
  }

  bool resize(String? tabId, int columns, int rows) {
    final handle = _handles[tabId];
    if (handle == null) return false;
    handle.resize(columns, rows);
    return true;
  }

  /// Forget only the encrypted reference. Do not kill a remote session.
  Future<void> clearReference(String workspaceId, String paneId) async {
    final workspace = _catalog.require(workspaceId);
    if (_catalog.descriptor(workspaceId, paneId) == null) return;
    try {
      await save(workspace.withoutSessionDescriptor(paneId));
    } on Object {
      throw StateError(currentL10n.couldntSaveChangesToTheTmux);
    }
  }

  Future<void> run(
    String workspaceId,
    String paneId, {
    required bool resume,
  }) async {
    final context = _resolve(workspaceId, paneId);
    final descriptor = _catalog.descriptor(workspaceId, paneId);
    await _verify(context, descriptor);
    if (resume && descriptor == null) {
      throw StateError(currentL10n.thisWorkspacePaneHasNoSaved);
    }
    if (!resume && descriptor != null) {
      throw StateError(currentL10n.thisWorkspacePaneAlreadyHasA);
    }
    if (_handles.containsKey(context.tab.id)) {
      throw StateError(currentL10n.thisWorkspacePaneIsAlreadyAttached);
    }
    final busyKey = context.key;
    if (_busy.contains(busyKey) || _operations.containsKey(context.tab.id)) {
      throw StateError(currentL10n.thisWorkspacePaneIsRunningA);
    }
    _busy.add(busyKey);
    final cancellation = SshExecCancellation();
    _operations[context.tab.id] = cancellation;
    changed();

    var createdByThisOperation = false;
    var createOutcomeUnknown = false;
    var descriptorCommittedToOutbox = false;
    WorkspaceSessionDescriptor? startedDescriptor;
    try {
      final probe = await service.probe(
        context.connection,
        cancellation: cancellation,
      );
      await _verify(context, descriptor);
      if (probe != TmuxProbeStatus.available) {
        throw StateError(currentL10n.tmuxIsntAvailableOnTheCurrent);
      }

      final sessionName = resume
          ? descriptor!.tmuxSessionName
          : WorkspaceSessionDescriptor.createForPane(
              paneId: paneId,
              hostId: context.hostId,
            ).tmuxSessionName;
      final sessionStatus = await service.hasSession(
        context.connection,
        sessionName,
        cancellation: cancellation,
      );
      await _verify(context, descriptor);
      if (sessionStatus == TmuxSessionStatus.unavailable) {
        throw StateError(currentL10n.tmuxIsntAvailableOnTheCurrent);
      }

      if (resume) {
        if (sessionStatus != TmuxSessionStatus.exists) {
          throw StateError(currentL10n.theSavedTmuxSessionNoLonger);
        }
      } else {
        // A generated name must be unused. An existing name is never attached
        // or overwritten as part of Start.
        if (sessionStatus != TmuxSessionStatus.absent) {
          throw StateError(currentL10n.couldntCreateANewTmuxSession);
        }
        startedDescriptor = WorkspaceSessionDescriptor(
          paneId: paneId,
          hostId: context.hostId,
          tmuxSessionName: sessionName,
        );
        try {
          await service.createSession(
            context.connection,
            sessionName,
            cancellation: cancellation,
          );
          createdByThisOperation = true;
        } on TmuxServiceException catch (error) {
          createOutcomeUnknown = switch (error.reason) {
            TmuxServiceFailureReason.timeout ||
            TmuxServiceFailureReason.cancelled ||
            TmuxServiceFailureReason.transportFailure => true,
            TmuxServiceFailureReason.invalidSessionName ||
            TmuxServiceFailureReason.invalidTerminalSize ||
            TmuxServiceFailureReason.commandFailure => false,
          };
          rethrow;
        } on Object {
          // Injectable adapters and unexpected transport wrappers can fail
          // after the remote server has accepted the create command.
          createOutcomeUnknown = true;
          rethrow;
        }
        await _verify(context, descriptor);
        final createdStatus = await service.hasSession(
          context.connection,
          sessionName,
          cancellation: cancellation,
        );
        if (createdStatus != TmuxSessionStatus.exists) {
          throw StateError(currentL10n.couldntConfirmTheTmuxSessionStarted);
        }

        // The confirmation may outlive the Vault or a concurrent layout edit.
        await _verify(context, descriptor);
        final updated = _catalog
            .require(workspaceId)
            .withSessionDescriptor(startedDescriptor);
        await save(
          updated,
          onLocalCommit: () => descriptorCommittedToOutbox = true,
        );
        await _verify(context, startedDescriptor);
      }

      final handle = await service.openAttach(
        context.connection,
        sessionName,
        columns: context.tab.terminal.viewWidth,
        rows: context.tab.terminal.viewHeight,
        cancellation: cancellation,
      );
      try {
        if (cancellation.isCancelled) {
          throw StateError(currentL10n.theSshConnectionClosedReconnectThe);
        }
        await _verify(context, resume ? descriptor : startedDescriptor);
        await _installTmuxAttach(context.tab, context.connection, handle);
      } on Object {
        if (identical(_handles[context.tab.id], handle)) {
          _handles.remove(context.tab.id);
        }
        handle.close();
        rethrow;
      }
      notice(
        resume
            ? currentL10n.attachedToTheSavedTmuxSession
            : currentL10n.theTmuxSessionStartedAndWas,
      );
    } on Object catch (error) {
      // If the create acknowledgement was lost, reconcile the exact random
      // name before leaving an orphaned remote session. A committed reference
      // must never be left pointing at a session we killed as compensation.
      if ((createdByThisOperation || createOutcomeUnknown) &&
          !descriptorCommittedToOutbox &&
          startedDescriptor != null) {
        try {
          final cleanupStatus = await service.hasSession(
            context.connection,
            startedDescriptor.tmuxSessionName,
          );
          if (cleanupStatus == TmuxSessionStatus.exists) {
            await service.killSession(
              context.connection,
              startedDescriptor.tmuxSessionName,
            );
          }
        } on Object {
          // The fixed, random session name is safe to leave for manual cleanup
          // if the transport or server no longer accepts the compensating kill.
        }
      }
      final message = _errorMessage(error);
      setError(message);
      throw StateError(message);
    } finally {
      if (identical(_operations[context.tab.id], cancellation)) {
        _operations.remove(context.tab.id);
      }
      _busy.remove(busyKey);
      changed();
    }
  }

  _Context _resolve(String workspaceId, String paneId) {
    final vaultId = _catalog.vaultId();
    if (vaultId == null) throw StateError(currentL10n.chooseAVaultFirst);
    final pane = _catalog.requirePane(workspaceId, paneId);
    final host = binding.sshHost(pane.hostId);
    if (host == null) {
      throw StateError(currentL10n.thisWorkspaceHostNoLongerExists);
    }
    final tab = panes.terminalTab(workspaceId, paneId);
    final connection = tab?.connection;
    if (tab == null ||
        connection == null ||
        tab.state != 'connected' ||
        canonicalJson(host.toJson()) != canonicalJson(tab.host?.toJson())) {
      throw StateError(currentL10n.connectTheHostForThisWorkspace);
    }
    return (
      key: (vaultId: vaultId, workspaceId: workspaceId, paneId: paneId),
      hostId: pane.hostId,
      tab: tab,
      connection: connection,
    );
  }

  bool _open(TerminalTabSession tab, SshConnection connection) =>
      !tab.closed &&
      identical(panes.tabById(tab.id), tab) &&
      identical(tab.connection, connection);

  Future<void> _verify(
    _Context context,
    WorkspaceSessionDescriptor? expected,
  ) async {
    final (:vaultId, :workspaceId, :paneId) = context.key;
    void checkBinding() {
      if (_catalog.vaultId() != vaultId ||
          !_open(context.tab, context.connection)) {
        throw StateError(currentL10n.theVaultOrSshConnectionChanged);
      }
      if (context.tab.host?.id != context.hostId ||
          !identical(panes.terminalTab(workspaceId, paneId), context.tab)) {
        throw StateError(currentL10n.theWorkspacePaneOrHostReference);
      }
    }

    checkBinding();
    final host = binding.sshHost(context.hostId);
    if (host == null ||
        canonicalJson(host.toJson()) !=
            canonicalJson(context.tab.host?.toJson())) {
      throw StateError(currentL10n.theSshHostSettingsChangedReconnect);
    }
    await binding.validate(context.tab, host);
    checkBinding();
    final current = _catalog.descriptor(workspaceId, paneId);
    if (current?.tmuxSessionName != expected?.tmuxSessionName ||
        current?.hostId != expected?.hostId) {
      throw StateError(currentL10n.theWorkspaceTmuxReferenceChangedReload);
    }
  }

  Future<void> _installTmuxAttach(
    TerminalTabSession tab,
    SshConnection connection,
    TmuxAttachHandle handle,
  ) async {
    tab.resetOutputCoalescer(flushPending: true);
    final previousSubscription = tab.outputSubscription;
    await previousSubscription?.cancel();
    if (!_open(tab, connection)) {
      throw StateError(currentL10n.theSshConnectionClosedReconnectThe);
    }
    _handles[tab.id] = handle;
    tab.resetOutputCoalescer(flushPending: false);
    bool current() =>
        _open(tab, connection) && identical(_handles[tab.id], handle);
    final coalescer = TerminalOutputCoalescer(
      onFlush: (batch) {
        if (!current()) return;
        tab.terminal.write(batch);
        tab.publishOutputToFanout(batch);
      },
    );
    tab.outputCoalescer = coalescer;
    tab.outputSubscription = utf8.decoder
        .bind(handle.stdout)
        .listen(
          (text) {
            if (current()) coalescer.add(text);
          },
          onError: (Object error) {
            if (current()) connectionEnded(tab, connection, error: error);
          },
          onDone: () {
            if (current()) connectionEnded(tab, connection);
          },
        );
    // The first shell is no longer interactive. Closing only its SSH channel
    // keeps this authenticated SSHClient (and Relay transport) available for
    // the tmux PTY, SFTP, and port forwarding.
    try {
      connection.session.close();
    } on Object {
      // Lightweight test connectors may not expose a concrete shell channel.
    }
  }

  String _errorMessage(Object error) {
    if (error is TmuxServiceException) {
      return switch (error.reason) {
        TmuxServiceFailureReason.cancelled =>
          currentL10n.theSshConnectionClosedReconnectThe,
        TmuxServiceFailureReason.timeout =>
          currentL10n.theTmuxActionTimedOutCheck,
        TmuxServiceFailureReason.invalidSessionName ||
        TmuxServiceFailureReason.invalidTerminalSize ||
        TmuxServiceFailureReason.commandFailure ||
        TmuxServiceFailureReason.transportFailure =>
          currentL10n.couldntCompleteTheTmuxSessionAction,
      };
    }
    if (error is StateError) {
      return error.message;
    }
    return currentL10n.couldntCompleteTheTmuxSessionAction;
  }
}
