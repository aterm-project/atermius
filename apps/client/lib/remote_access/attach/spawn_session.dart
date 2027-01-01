// `spawn.session` (protocol §14.8, design §7.7a): a requester asks the
// target to open one of the account's saved SSH or Telnet Hosts itself. The
// target resolves the Host in the Vault it has open (credentials never cross
// the link) and opens it exactly as its own user would, as an ordinary tab of
// its own, only without activating it (I17). The requester is attached to
// that tab like `attach.terminal` in control mode; the target's user can
// type in it at any time (I16). Closing the tab on the requester only
// detaches: the tab stays the target's until its user closes it. While the
// tab connects, its state and the questions it waits on (SSH host key,
// keyboard-interactive) travel as CTRL messages on the same channel, so the
// requester can answer them; whichever side answers first wins.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../domain/known_host.dart' show SavedHostKey;
import '../contracts.dart';
import 'attach_host.dart';
import 'terminal_attach_handler.dart';

/// Requested by `spawn.session` (protocol §14.8).
@immutable
class RemoteHostSpawnRequest {
  const RemoteHostSpawnRequest({
    required this.spawnedBy,
    required this.vaultId,
    required this.hostId,
    required this.protocol,
    required this.columns,
    required this.rows,
    this.reattach,
  });

  final String spawnedBy;
  final String vaultId;
  final String hostId;

  /// [RemoteSessionProtocol.ssh] or [RemoteSessionProtocol.telnet].
  final RemoteSessionProtocol protocol;
  final int columns;
  final int rows;

  /// The session the requester had before (reconnect): attached again while
  /// the target still has that tab.
  final String? reattach;
}

/// The connect state of an opened Host session as the requester sees it:
/// [failed] is a first connection that did not come up (the tab shows the
/// failure and Retry), [disconnected] a session that was connected and
/// dropped (the target may be reconnecting it).
enum RemoteSpawnedState { connecting, connected, failed, disconnected }

/// Kinds of [RemoteSpawnPrompt] (protocol §14.8).
abstract final class RemoteSpawnPromptKind {
  static const sshHostKey = 'ssh_host_key';
  static const sshUserInfo = 'ssh_user_info';
  static const other = 'other';
}

/// Wire limits of the prompt relay. Keyboard-interactive texts are shortened
/// to these (the receiving dialog sanitizes them again); an answer larger
/// than [maxAnswerBytes] is refused.
abstract final class RemoteSpawnLimits {
  static const maxPrompts = 8;
  static const maxKnownKeys = 8;
  static const maxNameChars = 256;
  static const maxInstructionChars = 1024;
  static const maxPromptChars = 256;
  static const maxResponseChars = 1024;
  static const maxAnswerBytes = 24 * 1024;
  static const maxErrorChars = 512;
  static const maxIdChars = 40;
}

String _clip(String value, int max) =>
    value.length <= max ? value : value.substring(0, max);

/// One question a spawned session waits on, as it travels to the requester
/// (CTRL `prompt`). Never carries a credential.
@immutable
class RemoteSpawnPrompt {
  const RemoteSpawnPrompt._(this.id, this.kind, this.fields);

  /// An SSH host key review (protocol §14.8 `ssh_host_key`).
  factory RemoteSpawnPrompt.hostKey({
    required String id,
    required String host,
    required int port,
    required String algorithm,
    required String fingerprint,
    required bool revoked,
    bool changed = false,
    List<SavedHostKey> savedKeys = const [],
    List<String> legacyAlgorithms = const [],
    bool offline = false,
  }) => RemoteSpawnPrompt._(id, RemoteSpawnPromptKind.sshHostKey, {
    'host': _clip(host, 255),
    'port': port,
    'key_type': _clip(algorithm, 64),
    'fingerprint': _clip(fingerprint, 128),
    'key_status': changed
        ? 'changed'
        : revoked
        ? 'revoked'
        : 'new',
    if (changed)
      'known_keys': [
        for (final saved in savedKeys.take(RemoteSpawnLimits.maxKnownKeys))
          {
            'key_type': _clip(saved.algorithm, 64),
            'fingerprint': _clip(saved.fingerprint, 128),
          },
      ],
    if (legacyAlgorithms.isNotEmpty)
      'legacy_algorithms': [
        for (final name in legacyAlgorithms.take(8)) _clip(name, 64),
      ],
    if (offline) 'offline': true,
  });

  /// A keyboard-interactive request (password, one-time code).
  factory RemoteSpawnPrompt.userInfo({
    required String id,
    required String name,
    required String instruction,
    required List<({String text, bool echo})> prompts,
  }) => RemoteSpawnPrompt._(id, RemoteSpawnPromptKind.sshUserInfo, {
    'name': _clip(name, RemoteSpawnLimits.maxNameChars),
    'instruction': _clip(instruction, RemoteSpawnLimits.maxInstructionChars),
    'prompts': [
      for (final prompt in prompts.take(RemoteSpawnLimits.maxPrompts))
        {
          'text': _clip(prompt.text, RemoteSpawnLimits.maxPromptChars),
          'echo': prompt.echo,
        },
    ],
  });

  /// A question this build cannot describe: the requester can only reject
  /// it (or leave it to the target's user).
  factory RemoteSpawnPrompt.other({required String id}) =>
      RemoteSpawnPrompt._(id, RemoteSpawnPromptKind.other, const {});

  final String id;
  final String kind;
  final Map<String, Object?> fields;

  /// Approving needs an explicit confirmation (a host key that differs from
  /// the trusted one, or one the user revoked before), on whichever side
  /// answers.
  bool get dangerous => changed || revoked;

  bool get changed =>
      kind == RemoteSpawnPromptKind.sshHostKey &&
      fields['key_status'] == 'changed';
  bool get revoked =>
      kind == RemoteSpawnPromptKind.sshHostKey &&
      fields['key_status'] == 'revoked';

  Map<String, Object?> toMessage() => {
    't': 'prompt',
    'id': id,
    'kind': kind,
    ...fields,
  };

  /// Validates a CTRL `prompt` from the target; null when malformed.
  static RemoteSpawnPrompt? parse(Map<String, Object?> message) {
    final id = message['id'], kind = message['kind'];
    if (id is! String ||
        id.isEmpty ||
        id.length > RemoteSpawnLimits.maxIdChars ||
        kind is! String) {
      return null;
    }
    switch (kind) {
      case RemoteSpawnPromptKind.sshHostKey:
        final host = message['host'], port = message['port'];
        final algorithm = message['key_type'];
        final fingerprint = message['fingerprint'];
        final status = message['key_status'];
        final legacy = message['legacy_algorithms'];
        final known = message['known_keys'];
        if (host is! String ||
            host.isEmpty ||
            port is! int ||
            port < 1 ||
            port > 65535 ||
            algorithm is! String ||
            fingerprint is! String ||
            fingerprint.isEmpty ||
            (status != 'new' && status != 'revoked' && status != 'changed') ||
            (legacy != null &&
                (legacy is! List || !legacy.every((n) => n is String))) ||
            (known != null &&
                (known is! List ||
                    known.length > RemoteSpawnLimits.maxKnownKeys))) {
          return null;
        }
        final savedKeys = <SavedHostKey>[];
        for (final key in (known as List?) ?? const []) {
          if (key is! Map) return null;
          final type = key['key_type'], digest = key['fingerprint'];
          if (type is! String || digest is! String) return null;
          savedKeys.add((algorithm: type, fingerprint: digest));
        }
        return RemoteSpawnPrompt.hostKey(
          id: id,
          host: host,
          port: port,
          algorithm: algorithm,
          fingerprint: fingerprint,
          revoked: status == 'revoked',
          changed: status == 'changed',
          savedKeys: savedKeys,
          legacyAlgorithms: legacy == null
              ? const []
              : (legacy as List).cast<String>(),
          offline: message['offline'] == true,
        );
      case RemoteSpawnPromptKind.sshUserInfo:
        final name = message['name'], instruction = message['instruction'];
        final prompts = message['prompts'];
        if (name is! String ||
            instruction is! String ||
            prompts is! List ||
            prompts.length > RemoteSpawnLimits.maxPrompts) {
          return null;
        }
        final parsed = <({String text, bool echo})>[];
        for (final prompt in prompts) {
          if (prompt is! Map) return null;
          final text = prompt['text'], echo = prompt['echo'];
          if (text is! String || echo is! bool) return null;
          parsed.add((text: text, echo: echo));
        }
        return RemoteSpawnPrompt.userInfo(
          id: id,
          name: name,
          instruction: instruction,
          prompts: parsed,
        );
      default:
        // Kinds a newer target adds read as `other`: answerable with no.
        return RemoteSpawnPrompt.other(id: id);
    }
  }

  String get host => fields['host'] as String? ?? '';
  int get port => fields['port'] as int? ?? 0;
  String get algorithm => fields['key_type'] as String? ?? '';
  String get fingerprint => fields['fingerprint'] as String? ?? '';
  List<SavedHostKey> get savedKeys => [
    for (final key in (fields['known_keys'] as List?) ?? const [])
      (
        algorithm: (key as Map)['key_type'] as String,
        fingerprint: key['fingerprint'] as String,
      ),
  ];
  List<String> get legacyAlgorithms =>
      (fields['legacy_algorithms'] as List?)?.cast<String>() ?? const [];
  bool get offline => fields['offline'] == true;
  String get name => fields['name'] as String? ?? '';
  String get instruction => fields['instruction'] as String? ?? '';
  List<({String text, bool echo})> get prompts => [
    for (final prompt in (fields['prompts'] as List?) ?? const [])
      (text: (prompt as Map)['text'] as String, echo: prompt['echo'] as bool),
  ];
}

/// CTRL `prompt.answer` (requester → target).
Map<String, Object?> remoteSpawnAnswer(
  String id, {
  bool approve = false,
  bool confirmDangerous = false,
  List<String>? responses,
  bool userInfo = false,
}) => {
  't': 'prompt.answer',
  'id': id,
  if (userInfo) 'responses': responses else 'approve': approve,
  if (!userInfo && approve && confirmDangerous) 'confirm_dangerous': true,
};

/// Whether [responses] fit one answer (protocol §14.8).
bool remoteSpawnResponsesFit(List<String> responses) =>
    responses.length <= RemoteSpawnLimits.maxPrompts &&
    responses.every((r) => r.length <= RemoteSpawnLimits.maxResponseChars) &&
    utf8.encode(jsonEncode(responses)).length <=
        RemoteSpawnLimits.maxAnswerBytes;

/// What `spawn.session` needs from the app about one Host session it
/// opened: its connect state and the question it waits on. Notifies on
/// every change.
abstract interface class RemoteSpawnedSession implements Listenable {
  RemoteSpawnedState get state;

  /// Why the first connection failed or the session dropped (shown on the
  /// requester), or null.
  String? get error;

  /// The disconnect reason code of a [RemoteSpawnedState.disconnected]
  /// session (`remote_closed`, `transport_error`, ...), or null.
  String? get reason;

  /// The question the session waits on, or null.
  RemoteSpawnPrompt? get prompt;

  /// Answers the open prompt [id] (host key and `other`: [approve];
  /// keyboard-interactive: [responses], null cancels). Approving a
  /// [RemoteSpawnPrompt.dangerous] prompt needs [confirmDangerous]. Returns
  /// false when [id] is not the open prompt or the answer was refused.
  bool answer(
    String id, {
    bool approve = false,
    bool confirmDangerous = false,
    List<String>? responses,
  });

  /// Tries again: the first connection after [RemoteSpawnedState.failed],
  /// a reconnect after [RemoteSpawnedState.disconnected]. Nothing while the
  /// session is connected or connecting.
  void retry();
}

/// The app side of `spawn.session` (AppController provides it).
abstract interface class RemoteSessionSpawnHost {
  /// Opens [RemoteHostSpawnRequest.hostId] of the Vault this device has open
  /// as a new tab of this device without activating it (I17), connecting
  /// from this device with this device's copy of the Host. Returns the tab
  /// id as soon as the tab exists; the connection may still be in progress.
  /// Throws [RemoteAccessException] `HOST_NOT_FOUND` (not in the open Vault,
  /// another protocol) or `HOST_UNAVAILABLE` (it could not be started here),
  /// leaving no tab.
  Future<String> openSpawnedHost(RemoteHostSpawnRequest request);

  /// The connect state and prompts of a tab [openSpawnedHost] opened for
  /// [requesterDeviceId], while that tab is open.
  RemoteSpawnedSession? spawnedSession(
    String sessionId,
    String requesterDeviceId,
  );

  /// How many tabs opened for [requesterDeviceId] are open.
  int openedCount(String requesterDeviceId);
}

/// `spawn.session` (protocol §14.8).
class SpawnSessionHandler implements RemoteChannelHandler {
  SpawnSessionHandler(this.attachments, this.sessions, {this.maxOpen = 16});

  final RemoteTerminalAttachments attachments;
  final RemoteSessionSpawnHost sessions;

  /// Open tabs one requester may have had opened here at a time
  /// (CHANNEL_LIMIT beyond; the requester then connects through egress).
  final int maxOpen;

  /// Opens running right now, per requester: they count against [maxOpen].
  final Map<String, int> _opening = {};

  @override
  String get kind => RemoteChannelKind.spawnSession;

  @override
  Future<RemoteChannelAcceptance> accept(RemoteInboundOpen open) async {
    if (open.serverTerminated) {
      throw const RemoteAccessException(RemoteErrorCode.unsupportedKind);
    }
    // Starting a connection here uses this device's network and Vault
    // credentials: never for a `limited` (Web) grant.
    if (open.tier != RemoteRequesterTier.strong) {
      throw const RemoteAccessException(RemoteErrorCode.featureOff);
    }
    final request = _parse(open);
    final requester = open.requesterDeviceId;
    final previous = request.reattach;
    if (previous != null) {
      final session = attachments.host.terminal(previous);
      final spawned = sessions.spawnedSession(previous, requester);
      if (session != null && spawned != null) {
        return _attach(open, session, spawned, request, reattached: true);
      }
    }
    final opening = _opening[requester] ?? 0;
    if (sessions.openedCount(requester) + opening >= maxOpen) {
      throw const RemoteAccessException(RemoteErrorCode.channelLimit);
    }
    _opening[requester] = opening + 1;
    final String sessionId;
    try {
      sessionId = await sessions.openSpawnedHost(request);
    } finally {
      final left = (_opening[requester] ?? 1) - 1;
      if (left <= 0) {
        _opening.remove(requester);
      } else {
        _opening[requester] = left;
      }
    }
    final session = attachments.host.terminal(sessionId);
    final spawned = sessions.spawnedSession(sessionId, requester);
    if (session == null || spawned == null) {
      // Closed again before it could be attached.
      throw const RemoteAccessException(RemoteErrorCode.hostUnavailable);
    }
    return _attach(open, session, spawned, request, reattached: false);
  }

  RemoteChannelAcceptance _attach(
    RemoteInboundOpen open,
    RemoteAttachableTerminal session,
    RemoteSpawnedSession spawned,
    RemoteHostSpawnRequest request, {
    required bool reattached,
  }) => attachments.attach(
    open: open,
    session: session,
    control: true,
    raw: false,
    size: (columns: request.columns, rows: request.rows),
    extraInfo: {
      'session_id': session.sessionId,
      'state': spawned.state.name,
      'reattached': reattached,
    },
    extension: _SpawnSessionRelay(spawned),
  );

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static RemoteHostSpawnRequest _parse(RemoteInboundOpen open) {
    final params = open.params;
    final vaultId = params['vault_id'], hostId = params['host_id'];
    final protocol = switch (params['protocol']) {
      'ssh' => RemoteSessionProtocol.ssh,
      'telnet' => RemoteSessionProtocol.telnet,
      _ => null,
    };
    final reattach = params['session_id'];
    if (vaultId is! String ||
        !_uuid.hasMatch(vaultId) ||
        hostId is! String ||
        hostId.isEmpty ||
        hostId.length > 64 ||
        protocol == null ||
        (reattach != null &&
            (reattach is! String ||
                reattach.isEmpty ||
                reattach.length > 64))) {
      throw const RemoteAccessException(RemoteErrorCode.protocolError);
    }
    var columns = 80, rows = 24;
    if (params.containsKey('columns') || params.containsKey('rows')) {
      final size = remoteTerminalSize(params['columns'], params['rows']);
      if (size == null) {
        throw const RemoteAccessException(RemoteErrorCode.protocolError);
      }
      columns = size.columns;
      rows = size.rows;
    }
    return RemoteHostSpawnRequest(
      spawnedBy: open.requesterDeviceId,
      vaultId: vaultId.toLowerCase(),
      hostId: hostId,
      protocol: protocol,
      columns: columns,
      rows: rows,
      reattach: reattach as String?,
    );
  }
}

/// Carries one opened session's state and prompts to the requester that
/// opened it, and its answers and retries back (one per viewer channel).
class _SpawnSessionRelay implements RemoteAttachExtension {
  _SpawnSessionRelay(this.session);

  final RemoteSpawnedSession session;
  void Function(Map<String, Object?> message)? _send;
  RemoteSpawnedState? _sentState;
  String? _sentPromptId;

  @override
  void start(void Function(Map<String, Object?> message) send) {
    _send = send;
    session.addListener(_sync);
    _sync();
  }

  void _sync() {
    final send = _send;
    if (send == null) return;
    final state = session.state;
    if (state != _sentState) {
      _sentState = state;
      final error = session.error, reason = session.reason;
      send({
        't': 'state',
        'state': state.name,
        if (error != null && error.isNotEmpty)
          'error': _clip(error, RemoteSpawnLimits.maxErrorChars),
        if (reason != null && reason.isNotEmpty) 'reason': _clip(reason, 64),
      });
    }
    final prompt = session.prompt;
    if (prompt?.id != _sentPromptId) {
      final closed = _sentPromptId;
      if (closed != null) send({'t': 'prompt.closed', 'id': closed});
      _sentPromptId = prompt?.id;
      if (prompt != null) send(prompt.toMessage());
    }
  }

  @override
  void onControl(Map<String, Object?> message) {
    switch (message['t']) {
      case 'prompt.answer':
        final id = message['id'];
        if (id is! String || id.isEmpty) return;
        final responses = message['responses'];
        List<String>? texts;
        if (responses is List) {
          if (responses.length > RemoteSpawnLimits.maxPrompts ||
              !responses.every(
                (r) =>
                    r is String &&
                    r.length <= RemoteSpawnLimits.maxResponseChars,
              )) {
            return;
          }
          texts = List<String>.of(responses.cast<String>());
        }
        session.answer(
          id,
          approve: message['approve'] == true,
          confirmDangerous: message['confirm_dangerous'] == true,
          responses: texts,
        );
      case 'retry':
        session.retry();
        // The requester shows "connecting" now: the state it should show
        // instead is sent again even when the retry changed nothing.
        _sentState = null;
        _sync();
    }
  }

  @override
  void stop() {
    _send = null;
    session.removeListener(_sync);
  }
}
