import 'package:xterm/xterm.dart';

import '../console/local_console.dart';
import '../desktop/desktop_session.dart';
import '../domain/models.dart';
import '../ssh/ssh_service.dart';
import 'mcp_access_policy.dart';
import 'mcp_ui.dart';

/// A question a session waits on (an SSH host key or RDP certificate review)
/// as MCP shows it: what kind it is, the facts its dialog shows, and the way
/// to answer it. Never contains credentials.
class McpSessionPrompt {
  const McpSessionPrompt({
    required this.id,
    required this.kind,
    required this.details,
    required this.answer,
    this.warning,
  });

  /// Names exactly this question: an answer for another ID is refused, so a
  /// late answer can never reach a newer question.
  final String id;

  /// Stable name of the request type: `ssh_host_key`, `rdp_certificate`, or
  /// `other` for one this build cannot describe.
  final String kind;

  /// The facts the question's dialog shows (host, port, fingerprint, …).
  final Map<String, Object?> details;

  /// Set when approving is dangerous (the identity changed, or was revoked
  /// before): says why. Approving then needs an explicit confirmation.
  final String? warning;

  /// Answers the question. Completes with false when it could not be
  /// applied (it was answered or dropped meanwhile, or saving failed).
  final Future<bool> Function(bool approve) answer;

  bool get dangerous => warning != null;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    ...details,
    'dangerous': dangerous,
    'warning': ?warning,
  };
}

/// Live views, never copies of credentials or decrypted Vault records.
class McpSession {
  const McpSession({
    required this.id,
    required this.name,
    required this.kind,
    required this.state,
    required this.isAlive,
    required this.focus,
    required this.close,
    required this.input,
    this.hostId,
    this.terminal,
    this.desktop,
    this.connection,
    this.notice,
    this.isFocused,
    this.prompt,
    this.dialogOpen,
    this.error,
  });
  final String id, name, kind, state;
  final String? hostId;
  final bool Function() isAlive;
  final void Function() focus;
  final Future<void> Function() close;
  final void Function(String) input;
  final Terminal? terminal;
  final DesktopSession? desktop;
  final SshConnection? connection;

  /// Shows a short notice in a session without a terminal (a remote
  /// desktop), so what an external AI client does to it is visible there.
  final void Function(String text)? notice;

  /// Whether this is the tab the user is looking at in Atermius.
  final bool Function()? isFocused;

  /// The question this session's connection waits on, if any.
  final McpSessionPrompt? Function()? prompt;

  /// Whether a dialog is open over this session's pane (a login challenge,
  /// a confirmation): something only the `ui_*` tools can read and answer.
  final bool Function()? dialogOpen;

  /// Why the last connection attempt failed, as the pane shows it. Never
  /// credentials.
  final String? Function()? error;

  /// The protocol this session connects with ([kind] names it), or null for
  /// a local console. A multi-protocol Host can have sessions of several
  /// protocols open at once.
  HostProtocol? get protocol {
    for (final value in HostProtocol.values) {
      if (value.name == kind) return value;
    }
    return null;
  }

  /// The state MCP reports: [waitingState] while a question is open.
  String get reportedState => prompt?.call() == null ? state : waitingState;

  /// Reported instead of [state] while the session waits for an answer.
  static const waitingState = 'waiting';

  /// Whether the session is still on its way somewhere: connecting without
  /// anything for a client to answer or look at.
  bool get settling =>
      (state == 'connecting' || state == 'reconnecting') &&
      prompt?.call() == null &&
      !(dialogOpen?.call() ?? false);

  /// The policy identity this live session is authorized under. Console
  /// (local shell/serial) sessions use [mcpLocalDeviceHostId]; a remote
  /// session without a saved host, or one claiming the reserved local
  /// identity, cannot be attributed and is denied (null).
  String? get accessHostId => kind == 'console'
      ? mcpLocalDeviceHostId
      : hostId == mcpLocalDeviceHostId || hostId == mcpAppUiAccessId
      ? null
      : hostId;

  Map<String, Object?> toJson() {
    final terminal = this.terminal;
    final prompt = this.prompt?.call();
    final error = this.error?.call();
    return {
      'id': id,
      'name': name,
      'kind': kind,
      'state': prompt == null ? state : waitingState,
      if (prompt != null) 'prompt': prompt.toJson(),
      if (dialogOpen?.call() ?? false) 'dialog_open': true,
      if (error != null && error.isNotEmpty)
        'error': error.length > 500 ? '${error.substring(0, 500)}…' : error,
      if (kind != 'console' && hostId != null) 'host_id': hostId,
      if (protocol case final protocol?) 'protocol': protocol.name,
      'focused': isFocused?.call() ?? false,
      'terminal_available': terminal != null,
      if (terminal != null) ...{
        'columns': terminal.viewWidth,
        'rows': terminal.viewHeight,
        'alternate_screen': terminal.isUsingAltBuffer,
      },
      'ssh_exec_available': connection != null,
      'sftp_available': connection != null,
    };
  }
}

/// A host group as MCP shows it: names only, never credentials or defaults.
class McpGroup {
  const McpGroup({required this.id, required this.name, this.parentId});
  final String id, name;
  final String? parentId;
}

/// Requests an attended local export. No credentials or path come back to MCP.
/// [host] is the saved record as the host list holds it; [protocol] names
/// which of its protocols' password is exported (null: its default).
typedef McpPasswordExport =
    Future<bool> Function(
      HostRecord host,
      McpCallContext context, {
      HostProtocol? protocol,
    });

class McpWorkspace {
  const McpWorkspace({
    required this.scope,
    required this.describe,
    required this.hosts,
    required this.sessions,
    required this.connect,
    required this.openConsole,
    this.groups = _noGroups,
    this.localDeviceSupported = _localConsoleSupported,
    this.ui,
    this.requestPasswordExport,
    this.uiFrame = mcpDefaultUiFrame,
  });

  /// Null while locked, retired, or not ready. Changes across Vault/profile switches.
  final String? Function() scope;
  final Map<String, Object?> Function() describe;
  final List<HostRecord> Function() hosts;
  final List<McpSession> Function() sessions;
  final Future<void> Function(HostRecord) connect;
  final Future<void> Function() openConsole;

  /// Host groups of the workspace. The tool runner shows only groups that
  /// lead to a host the caller may see.
  final List<McpGroup> Function() groups;

  /// Whether this workspace can open local shell/serial sessions, so the
  /// local-device policy choice is meaningful to show.
  final bool Function() localDeviceSupported;

  /// Looks at and operates this window's interface for the `ui_*` tools.
  /// Null where there is none (tests, a platform without one).
  final McpUiDriver? ui;
  final McpPasswordExport? requestPasswordExport;

  /// What a frame of the interface that is not a session (see
  /// [McpUiTagKind.frame]) belongs to: the ID of a saved host (a file
  /// manager pane), [mcpAppUiAccessId] for an area that belongs to no
  /// machine (Home, settings), or null when unknown, which is denied.
  final String? Function(String frameId) uiFrame;
}

/// Frames every workspace has: the Home area's pages and the admin site.
String? mcpDefaultUiFrame(String frameId) =>
    frameId == 'admin' || frameId.startsWith('home:') ? mcpAppUiAccessId : null;

List<McpGroup> _noGroups() => const [];

// Android has serial sessions (USB adapters) without a local shell; they
// are local-device sessions too, so the policy choice must be offered there.
bool _localConsoleSupported() =>
    localConsoleSupported || serialConsoleSupported;

/// What MCP shows of a saved host: never its credential, login or manifest.
/// [visible] tells whether another host may be named (a jump host the
/// caller cannot see is left out, not just its details).
///
/// A Host is one machine that may offer several protocols
/// (docs/MULTI-PROTOCOL-HOSTS.md): `protocols` lists each with its own port
/// and username, the default first, and `default_protocol` names it. The
/// top-level `protocol`, `port` and `username` stay the default protocol's,
/// as before.
Map<String, Object?> mcpHostMetadata(
  HostRecord host, {
  bool Function(String hostId)? visible,
}) {
  final record = host.canonical;
  final jump = record.jumpHostId;
  final lastConnected = record.lastConnected;
  // Reported by the remote system itself: informational, untrusted text.
  final system = record.detectedOperatingSystem;
  return {
    'id': record.id,
    'name': record.name,
    'address': record.address,
    'port': record.port,
    'protocol': record.protocol.name,
    'username': record.username,
    'default_protocol': record.defaultProtocol.name,
    'protocols': [
      for (final endpoint in record.endpoints)
        {
          'protocol': endpoint.protocol.name,
          'port': endpoint.port,
          'username': endpoint.username,
        },
    ],
    if (record.groupId != null) 'group_id': record.groupId,
    'tags': List.of(host.tags),
    'favorite': host.isFavorite,
    if (jump != null && visible != null && visible(jump)) 'jump_host_id': jump,
    if (lastConnected != null)
      'last_connected': lastConnected.toUtc().toIso8601String(),
    if (system != null)
      'os': {
        'family': system.family.name,
        'name': system.displayName,
        if (system.distributionId != null)
          'distribution': system.distributionId,
        if (system.version != null) 'version': system.version,
      },
  };
}

/// These messages are suitable for MCP clients; arbitrary exceptions are not.
class McpToolException implements Exception {
  const McpToolException(this.code, this.message, {this.data});
  final String code, message;

  /// Facts a client can act on, reported next to the code and the message
  /// (the question a connection waits on, the session that asks it). Never
  /// credentials. The message alone must still say everything: many clients
  /// show their model only the text.
  final Map<String, Object?>? data;
}

class McpCallContext {
  McpCallContext(this._validate, [this._refreshAuthorization]);
  final void Function() _validate;
  final Future<void> Function()? _refreshAuthorization;
  final List<void Function()> _cancellations = [];
  final List<void Function()> _guards = [];
  bool _cancelled = false;
  McpToolException? _reason;
  /// Output attached only to MCP content. Kept out of structured results and activity.
  String? pngBase64;
  bool get cancelled => _cancelled;
  void check() {
    if (_cancelled) {
      throw _reason ??
          const McpToolException('cancelled', 'Request cancelled.');
    }
    _validate();
    for (final guard in _guards) {
      guard();
    }
  }

  /// Checks again at a sensitive local side effect after waiting for a user.
  Future<void> checkFresh() async {
    check();
    await _refreshAuthorization?.call();
    check();
  }

  /// Adds a per-target authorization check (for example "this host is still
  /// read-write") that every later [check], including the final one before a
  /// result is released, must pass.
  void guard(void Function() guard) {
    _guards.add(guard);
    guard();
  }

  void onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
    } else {
      _cancellations.add(callback);
    }
  }

  void cancel([McpToolException? reason]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    for (final callback in _cancellations) {
      try {
        callback();
      } catch (_) {
        /* Continue cancelling remaining handles. */
      }
    }
    _cancellations.clear();
  }

  void finish() => _cancellations.clear();
}
