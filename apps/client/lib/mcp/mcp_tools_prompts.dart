part of 'mcp_tools.dart';

/// How long opening a tab is waited for before the call returns with the
/// session as it is.
const _openWait = {
  'type': 'integer',
  'minimum': 0,
  'maximum': 60,
  'description':
      'Most seconds to wait for the session to connect, ask a question or '
      'fail before returning it as it is (default 10).',
};

/// What a call that opens a connection does about an SSH host key question
/// on the way (see [_HostKeyPolicy]).
const _hostKey = {
  'type': 'string',
  'minLength': 1,
  'maxLength': 600,
  'description':
      'What to do when the connection asks to verify an SSH host key that is not trusted yet (first connection to the host, or to a jump host on the way). '
      '"accept_new" (default): trust the key and go on, like ssh -o StrictHostKeyChecking=accept-new; the result lists it in host_keys_trusted and says so in host_key_notice. '
      '"ask": answer nothing; the question is returned to you with its fingerprint. '
      'A fingerprint as the question shows it ("SHA256:…"; several separated by spaces): trust the key only when its fingerprint is one of them. '
      'Only a key that is new is ever trusted this way: one the user revoked before is always returned to you, and a key that differs from the trusted one still fails.',
};

/// The `host_key` argument: which SSH host key questions a call answers on
/// its own while it waits for a connection. Without the argument a new key
/// is trusted on first use, like `StrictHostKeyChecking=accept-new`, and the
/// result tells the client which key that was.
///
/// Only ever approves a question whose key is new for its host. A key the
/// user revoked before stays a question (it needs `confirm_dangerous`), and
/// so does one whose approval could only be queued (the Vault is out of
/// reach: approving ends the attempt anyway). A key that differs from the
/// trusted one is never asked about: the connection fails.
class _HostKeyPolicy {
  const _HostKeyPolicy._(this.acceptNew, this.fingerprints);

  /// Answers nothing: every question goes back to the client.
  static const ask = _HostKeyPolicy._(false, {});

  /// Trusts every new key on the way: the default.
  static const trustNew = _HostKeyPolicy._(true, {});

  final bool acceptNew;
  final Set<String> fingerprints;

  /// Whether no question is ever answered.
  bool get asks => !acceptNew && fingerprints.isEmpty;

  static final _digest = RegExp(r'^[A-Za-z0-9+/]{43}$');

  /// `SHA256:<base64 without padding>`, as Atermius and `ssh-keygen -l`
  /// write it; null for anything else.
  static String? _fingerprint(String token) {
    var digest = token;
    if (digest.length > 7 && digest.substring(0, 7).toUpperCase() == 'SHA256:') {
      digest = digest.substring(7);
    }
    digest = digest.replaceAll(RegExp(r'=+$'), '');
    return _digest.hasMatch(digest) ? 'SHA256:$digest' : null;
  }

  factory _HostKeyPolicy.parse(Object? value) {
    if (value == null) return trustNew;
    final tokens = (value as String)
        .split(RegExp(r'[\s,;]+'))
        .where((token) => token.isNotEmpty)
        .toList();
    if (tokens.length == 1 && tokens.single == 'ask') return ask;
    if (tokens.length == 1 && tokens.single == 'accept_new') return trustNew;
    final fingerprints = {for (final token in tokens) _fingerprint(token)};
    if (tokens.isEmpty || fingerprints.contains(null)) {
      throw const McpToolException(
        'invalid_arguments',
        'host_key must be "ask", "accept_new", or the SHA256 fingerprints you expect, exactly as a host key question shows them ("SHA256:" followed by 43 characters), separated by spaces. Nothing was opened.',
      );
    }
    return _HostKeyPolicy._(false, fingerprints.cast<String>());
  }

  /// Whether [prompt] is one this policy approves.
  bool approves(McpSessionPrompt prompt) =>
      prompt.kind == 'ssh_host_key' &&
      !prompt.dangerous &&
      prompt.details['key_status'] == 'new' &&
      prompt.details['offline'] != true &&
      (acceptNew || fingerprints.contains(prompt.details['fingerprint']));

  /// Whether [prompt] was left open because its key is not one of the
  /// fingerprints the client expects.
  bool mismatches(McpSessionPrompt prompt) =>
      fingerprints.isNotEmpty &&
      prompt.kind == 'ssh_host_key' &&
      !fingerprints.contains(prompt.details['fingerprint']);
}

const mcpPromptTools = [
  McpToolDefinition(
    'session_wait',
    'Wait until a session stops connecting: it is connected, it failed (error says why), it waits for an answer (state waiting with prompt: answer with session_answer_prompt) or a dialog opened over its pane (dialog_open: use ui_snapshot with this session_id). Returns at once when that is already so. Gives up after wait_seconds (default 10, max 60) with timed_out true, which is not an error: call again. Returns session (as in sessions_list), timed_out and waited_ms. Use it after host_connect returned pending, after answering a prompt, and instead of polling sessions_list. Requires read_only access.',
    {
      'session_id': _id,
      'wait_seconds': {
        'type': 'integer',
        'minimum': 0,
        'maximum': 60,
        'description': 'Most seconds to wait (default 10).',
      },
    },
    required: ['session_id'],
    title: 'Wait for a session',
  ),
  McpToolDefinition(
    'session_answer_prompt',
    'Answer the question a session waits on (state waiting): the prompt object in sessions_list, host_connect and session_wait results. Required: session_id, prompt_id (the id of that prompt; an answer for a prompt that is no longer open fails with prompt_changed and answers nothing) and approve (true to accept, false to reject). kind ssh_host_key: approving saves the host key fingerprint as trusted and the connection goes on; a key with key_status new (a first connection) is yours to decide, the user does not have to click: compare the fingerprint with one the user or the host\'s administrator gave you when you have one, and tell the user which fingerprint you trusted. kind rdp_certificate: approving saves the certificate fingerprint. A prompt with dangerous true (key_status changed: the server\'s identity differs from the saved one; key_status revoked: the user revoked this key before) may be an attack: STOP and ask the user; approve it only when the user told you, for this host, to accept it, and then pass confirm_dangerous true (without it the call fails with confirmation_required). Rejecting ends the connection attempt. After the answer the call waits up to wait_seconds (default 10) for what happens next and returns answered (approved or rejected), the answered prompt, the session as it is now (it may wait on another prompt: jump hosts ask one after another) and timed_out. Requires read_write access to the session\'s machine. Never retry automatically.',
    {
      'session_id': _id,
      'prompt_id': {
        'type': 'string',
        'minLength': 1,
        'maxLength': 40,
        'description': 'id of the prompt being answered.',
      },
      'approve': {
        'type': 'boolean',
        'description': 'true approves (trusts), false rejects.',
      },
      'confirm_dangerous': {
        'type': 'boolean',
        'description':
            'Must be true to approve a prompt whose dangerous is true.',
      },
      'wait_seconds': {
        'type': 'integer',
        'minimum': 0,
        'maximum': 60,
        'description':
            'Most seconds to wait for the session afterwards (default 10).',
      },
    },
    required: ['session_id', 'prompt_id', 'approve'],
    mutating: true,
    title: 'Answer a session prompt',
  ),
];

const _sessionClosed = McpToolException(
  'session_unavailable',
  'Session closed while the request was running.',
);

/// The facts of an answered prompt worth keeping in a result (and in the AI
/// activity panel): never more than its dialog showed.
Map<String, Object?> _promptFacts(McpSessionPrompt prompt) => {
  'id': prompt.id,
  'kind': prompt.kind,
  for (final key in const [
    'host',
    'port',
    'key_type',
    'fingerprint',
    'key_status',
    'known_fingerprint',
  ])
    if (prompt.details[key] != null) key: prompt.details[key],
  'dangerous': prompt.dangerous,
};

/// A host key a call approved on its own, as its result lists it.
Map<String, Object?> _trustedKey(McpSession session, McpSessionPrompt prompt) =>
    {
      for (final key in const ['host', 'port', 'key_type', 'fingerprint'])
        if (prompt.details[key] != null) key: prompt.details[key],
      'session_id': session.id,
    };

/// What a result says about the keys [trusted] lists, so that a client
/// that only reads the result's text still learns a key was trusted for it.
String _hostKeyNotice(List<Map<String, Object?>> trusted) {
  final keys = [
    for (final key in trusted)
      '${key['host']}${key['port'] == null ? '' : ':${key['port']}'} '
          '${key['key_type'] ?? 'key'} ${key['fingerprint']}',
  ];
  final count = trusted.length == 1
      ? 'a new SSH host key'
      : '${trusted.length} new SSH host keys';
  return 'Trusted $count on first connection without asking anybody: '
      '${keys.join('; ')}. It is saved as trusted for this host. If the user '
      'wants host keys checked, tell them the fingerprint; pass host_key '
      '"ask" or the expected fingerprint to decide yourself next time.';
}

/// How the question [prompt] of [session] is answered, for a client that
/// reads results and not the documentation.
String _answerWith(McpSession session, McpSessionPrompt prompt) =>
    'session_answer_prompt {session_id: "${session.id}", prompt_id: "${prompt.id}", approve: true}'
    '${prompt.dangerous ? ' is refused without confirm_dangerous: true, which needs the user\'s explicit word for this host' : ' accepts'}'
    '; approve: false rejects and ends the attempt. '
    '${prompt.dangerous ? 'Ask the user first.' : 'You may answer it yourself: nobody has to click in Atermius.'}';

extension _SessionFlow on McpToolRunner {
  /// Approves the question [session] waits on when [hostKey] allows it and
  /// the caller may change that machine; the key is added to [trusted].
  /// Completes with whether there was a question to deal with: it may have
  /// been answered by somebody else in the same moment, so look again.
  Future<bool> _approveHostKey(
    McpSession session,
    _HostKeyPolicy hostKey,
    List<Map<String, Object?>> trusted,
    Set<String> failed,
  ) async {
    final prompt = session.prompt?.call();
    if (prompt == null ||
        failed.contains(prompt.id) ||
        !hostKey.approves(prompt) ||
        !access(session.accessHostId).atLeast(McpAccessMode.readWrite)) {
      return false;
    }
    final key = _trustedKey(session, prompt);
    if (await prompt.answer(true)) {
      trusted.add(key);
    } else if (session.prompt?.call()?.id == prompt.id) {
      // Still the same question: answering it does not work. Report it.
      failed.add(prompt.id);
      return false;
    }
    return true;
  }

  /// Waits until [done] says so or [limit] has passed, looking again every
  /// few moments. The call's authorization is checked every time, so a
  /// revocation or cancellation ends the wait.
  /// Completes with whether [done] was reached.
  Future<bool> _waitFor(
    McpCallContext context,
    Duration limit,
    bool Function() done,
  ) async {
    final started = clock.now();
    Completer<void>? sleeping;
    Timer? timer;
    context.onCancel(() {
      timer?.cancel();
      final current = sleeping;
      if (current != null && !current.isCompleted) current.complete();
    });
    while (true) {
      context.check();
      if (done()) return true;
      if (clock.now().difference(started) >= limit) return false;
      final wake = sleeping = Completer<void>();
      timer = Timer(const Duration(milliseconds: 50), () {
        if (!wake.isCompleted) wake.complete();
      });
      await wake.future;
    }
  }

  /// Starts opening a tab with [start] and returns the new sessions [mine]
  /// accepts once they are connected, ask something or failed, or after
  /// `wait_seconds` as they are then. The tab goes on connecting in the
  /// application either way: a connection that needs an answer must never
  /// hold the call (and the client) until somebody clicks.
  Future<({List<McpSession> sessions, bool pending})> _openBounded(
    McpCallContext context,
    Map<String, dynamic> args,
    Future<void> Function() start,
    bool Function(McpSession) mine, {
    _HostKeyPolicy hostKey = _HostKeyPolicy.ask,
    List<Map<String, Object?>>? trusted,
  }) async {
    final before = workspace.sessions().map((s) => s.id).toSet();
    var finished = false;
    Object? failure;
    StackTrace? failureTrace;
    // Its errors are reported through the session (state failed) or, when no
    // tab was opened, rethrown below; never as an unhandled error.
    unawaited(
      Future<void>.sync(start).then<void>(
        (_) {
          finished = true;
        },
        onError: (Object error, StackTrace trace) {
          finished = true;
          failure = error;
          failureTrace = trace;
        },
      ),
    );
    List<McpSession> added() => workspace
        .sessions()
        .where((s) => !before.contains(s.id) && s.isAlive() && mine(s))
        .toList();
    final started = clock.now();
    final limit = Duration(seconds: args['wait_seconds'] as int? ?? 10);
    final unanswerable = <String>{};
    while (true) {
      final left = limit - clock.now().difference(started);
      final reached = await _waitFor(
        context,
        left.isNegative ? Duration.zero : left,
        () {
          if (finished) return true;
          final sessions = added();
          return sessions.isNotEmpty && !sessions.any((s) => s.settling);
        },
      );
      if (!reached || hostKey.asks) break;
      // A host key question the caller chose to accept beforehand: answered
      // here, and the wait goes on for what the connection does next (it
      // may ask about the next host on the way).
      var answered = false;
      for (final session in added()) {
        if (await _approveHostKey(
          session,
          hostKey,
          trusted ?? [],
          unanswerable,
        )) {
          answered = true;
        }
      }
      if (!answered) break;
    }
    context.check();
    final sessions = added();
    if (sessions.isEmpty && finished && failure != null) {
      Error.throwWithStackTrace(failure!, failureTrace ?? StackTrace.current);
    }
    return (
      sessions: sessions,
      pending: sessions.isEmpty ? !finished : sessions.any((s) => s.settling),
    );
  }

  McpSession? _liveSession(String id) => workspace
      .sessions()
      .where((s) => s.id == id && s.isAlive())
      .firstOrNull;

  Future<Map<String, Object?>> _promptCall(
    String name,
    Map<String, dynamic> args,
    McpCallContext context,
    McpSession session,
  ) async {
    final started = clock.now();
    final limit = Duration(seconds: args['wait_seconds'] as int? ?? 10);
    Future<Map<String, Object?>> outcome() async {
      // The session exactly as it was when the wait ended: what it shows a
      // moment later (the next call answered its prompt) is another state.
      Map<String, Object?>? seen;
      var closed = false;
      final reached = await _waitFor(context, limit, () {
        final now = _liveSession(session.id);
        closed = now == null;
        if (now != null && now.settling) return false;
        seen = now == null ? null : _sessionJson(now);
        return true;
      });
      context.check();
      if (!reached) {
        final now = _liveSession(session.id);
        closed = now == null;
        seen = now == null ? null : _sessionJson(now);
      }
      return {
        'session': seen,
        if (closed) 'closed': true,
        'timed_out': !reached && !closed,
        'waited_ms': clock.now().difference(started).inMilliseconds,
      };
    }

    if (name == 'session_wait') {
      final result = await outcome();
      if (result['session'] == null) throw _sessionClosed;
      return result;
    }
    final prompt = session.prompt?.call();
    if (prompt == null) {
      throw const McpToolException(
        'no_prompt',
        'This session is not waiting for an answer. Read its state with session_wait; a dialog over its pane (dialog_open) is operated with ui_snapshot and ui_click.',
      );
    }
    if (prompt.id != args['prompt_id']) {
      throw const McpToolException(
        'prompt_changed',
        'That prompt is no longer open: the session waits on a different one now. Nothing was answered. Read the session again and decide anew.',
      );
    }
    final approve = args['approve'] as bool;
    if (approve && prompt.dangerous && args['confirm_dangerous'] != true) {
      throw McpToolException(
        'confirmation_required',
        '${prompt.warning} Nothing was answered. Ask the user. To approve anyway, repeat the call with confirm_dangerous: true.',
      );
    }
    final facts = _promptFacts(prompt);
    final applied = await prompt.answer(approve);
    if (!applied) {
      // Still the same question: answering itself failed (the certificate
      // could not be saved). Otherwise somebody answered it first.
      if (_liveSession(session.id)?.prompt?.call()?.id == prompt.id) {
        throw const McpToolException(
          'prompt_failed',
          'Atermius could not apply the answer; the prompt is still open. Look at the session in Atermius before trying again.',
        );
      }
      throw const McpToolException(
        'prompt_changed',
        'The prompt was answered or dropped before this answer arrived. Nothing was answered by this call. Read the session again.',
      );
    }
    return {
      'answered': approve ? 'approved' : 'rejected',
      'prompt': facts,
      ...await outcome(),
    };
  }
}
