part of 'mcp_tools.dart';

bool isAndroidControlGoal(String goal) =>
    const {'controls', '查看控件', '读取控件树'}.contains(goal.trim().toLowerCase());

/// Interactive use in a saved desktop's own menu, including the web client
/// which cannot expose a listening HTTP server. Guest sessions are excluded.
Future<Map<String, Object?>> runLocalDesktopTask(
  DesktopSession desktop,
  String scope,
  String goal,
  bool observe,
  McpCallContext context,
) async {
  final host = desktop.savedHostId;
  final protocol = desktop.protocol;
  if (host == null ||
      protocol == null ||
      !desktop.ownsEndpoint(host, protocol) ||
      (!SkydivePair.active(scope) &&
          !(desktop.adbConnection != null && isAndroidControlGoal(goal)))) {
    throw _noDesktop;
  }
  final session = McpSession(
    id: scope,
    name: 'Open Skydive',
    kind: protocol.name,
    hostId: host,
    desktop: desktop,
    state: desktop.state,
    isAlive: () => desktop.state == 'connected',
    focus: () {},
    close: () async {},
    input: (_) {},
  );
  return _desktopTask(
    'desktop_task',
    {'session_id': scope, 'goal': goal, 'observe_only': observe},
    session,
    context,
    () {
      context.check();
      if (!desktop.ownsEndpoint(host, protocol)) throw _noDesktop;
    },
    scope,
  );
}

const _taskTools = [
  McpToolDefinition(
    'desktop_task',
    'Prefer for multi-step RDP/VNC/ADB tasks. Open Skydive follows changed frames and checks progress. On needs_action continue manually using the returned frame_id. On handoff wait for the user. Never include passwords, codes or secrets. Requires read_write.',
    {
      'session_id': _id,
      'goal': {
        'type': 'string',
        'minLength': 1,
        'maxLength': 600,
        'writeOnly': true,
        'description': 'On Android use controls to read the UI tree without an image. Use inspect for a snapshot or a visible goal such as click Settings then wait for General. Never include secrets.',
      },
      'max_width': {
        'type': 'integer',
        'minimum': 480,
        'maximum': 1600,
        'default': 1280,
      },
      'max_steps': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 16,
        'default': 8,
      },
      'timeout_seconds': {
        'type': 'integer',
        'minimum': 3,
        'maximum': 90,
        'default': 45,
      },
      'observe_only': {
        ..._bool,
        'default': false,
        'description':
            'Forbid all input. Inspection goals are always read-only.',
      },
    },
    required: ['session_id', 'goal'],
    title: 'Run a desktop task',
    mutating: true,
  ),
  McpToolDefinition(
    'desktop_stop',
    'Interrupt desktop_task. Does not undo input or close the remote session.',
    {'session_id': _id},
    required: ['session_id'],
    title: 'Stop a desktop task',
    mutating: true,
  ),
];

// A local choice in the protected settings panel. No tool can configure this.
// A key is only valid in the workspace and process in which it was entered.
class SkydivePair {
  SkydivePair._(this.uri, this._key, this.controlsHost);
  final Uri uri;
  final String _key;
  final String? controlsHost;
  static final _pairs = <String, SkydivePair>{};
  static bool active(String scope) => _pairs.containsKey(scope);
  static void disconnect(String scope) => _pairs.remove(scope);
  static void pair(String scope, String config) {
    if (config.length > 4096 || scope.isEmpty) throw const FormatException();
    final map = jsonDecode(config);
    if (map is! Map || map['url'] is! String || map['key'] is! String) {
      throw const FormatException();
    }
    final uri = Uri.parse(map['url'] as String);
    final key = map['key'] as String;
    final host = map['controls_host'];
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !(uri.scheme == 'wss' ||
            (uri.scheme == 'ws' &&
                const ['127.0.0.1', '::1'].contains(uri.host))) ||
        (host != null && host is! String)) {
      throw const FormatException();
    }
    _pairs[scope] = SkydivePair._(uri, key, host as String?);
  }

  String _proof(String role, String nonce) => Hmac(
    sha256,
    utf8.encode(_key),
  ).convert(utf8.encode('$role:$nonce')).toString();
}

Future<void> _settleDesktop(
  DesktopSession desktop,
  int start,
  int? fixed,
  void Function() check,
  Map step,
) async {
  if (fixed != null) {
    await Future<void>.delayed(Duration(milliseconds: fixed));
    return;
  }
  final timer = Stopwatch()..start();
  var last = start, changed = 0;
  final count = (step['text'] as String?)?.runes.length ?? 0;
  final limit = math.min(3000, 700 + count * 15);
  while (timer.elapsedMilliseconds < limit) {
    await Future<void>.delayed(const Duration(milliseconds: 35));
    check();
    final rev = desktop.display.frameRevision;
    if (rev != last) {
      last = rev;
      changed = timer.elapsedMilliseconds;
      continue;
    }
    if (rev == start
        ? timer.elapsedMilliseconds >= 300
        : timer.elapsedMilliseconds - changed >= 95) {
      break;
    }
  }
}

bool _safePlannerStep(Map<String, dynamic> step, String goal) {
  switch (step['type']) {
    case 'click' || 'double_click' || 'move':
      return step.length == 3;
    case 'scroll':
      final dy = step['dy'];
      return step.length == 4 && dy is int && dy != 0 && dy.abs() <= 8;
    case 'key':
      return step.length == 2 &&
          const {
            'tab',
            'shift+tab',
            'up',
            'down',
            'left',
            'right',
            'escape',
            'page_up',
            'page_down',
            'home',
            'end',
            'ctrl+l',
            'ctrl+f',
          }.contains(step['key']);
    case 'type':
      final text = step['text'];
      return step.length == 2 &&
          text is String &&
          text.isNotEmpty &&
          text.runes.length <= 256 &&
          goal.contains(text) &&
          !text.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'));
  }
  return false;
}

const _badPlanner = McpToolException(
  'planner_unavailable',
  'Check the local Open Skydive pairing and inspect the desktop before continuing.',
);
Future<Map<String, Object?>> _desktopTask(
  String name,
  Map<String, dynamic> args,
  McpSession session,
  McpCallContext context,
  void Function() checkSession,
  String? scope,
) async {
  checkSession();
  final desktop = session.desktop;
  if (desktop == null ||
      !desktop.ownsEndpoint(session.hostId, session.protocol) ||
      (session.kind != 'rdp' &&
          session.kind != 'vnc' &&
          session.kind != 'adb')) {
    throw _noDesktop;
  }
  final state = _desktopStates[desktop] ??= _DesktopState();
  if (name == 'desktop_stop') {
    final stop = state.stop;
    stop?.call();
    return {'stopping': stop != null};
  }
  if (state.stop != null || state.busy) {
    throw const McpToolException(
      'busy',
      'Another desktop operation is pending.',
    );
  }
  final goal = args['goal'] as String;
  if (goal.trim().isEmpty) throw const FormatException('goal required');
  final pair = SkydivePair._pairs[scope];
  final maxWidth = args['max_width'] as int? ?? 1280;
  final limit = args['max_steps'] as int? ?? 8;
  final seconds = args['timeout_seconds'] as int? ?? 45;
  final snapshot = const {
    'inspect',
    'controls',
    '查看控件',
    '读取控件树',
  }.contains(goal.trim().toLowerCase());
  final observe = snapshot || args['observe_only'] == true;
  final android = desktop.adbConnection;
  List<Map<String, Object>>? androidRows;
  final tree =
      android == null &&
      pair?.controlsHost != null &&
      pair!.controlsHost == session.hostId;
  final generation = desktop.displayGeneration;
  var input = desktop.inputRevision;
  var completed = 0, frames = 0;
  WebSocketChannel? socket;
  var stopped = false, timedOut = false;
  void stop() {
    stopped = true;
    unawaited(socket?.sink.close());
  }

  void guard() {
    checkSession();
    context.check();
    if (stopped ||
        pair != SkydivePair._pairs[scope] ||
        generation != desktop.displayGeneration ||
        input != desktop.inputRevision) {
      throw _staleFrame;
    }
  }

  void duringAction() {
    checkSession();
    context.check();
    if (stopped || pair != SkydivePair._pairs[scope]) throw _staleFrame;
  }

  state.stop = stop;
  state.view = null;
  context.onCancel(stop);
  final timer = Timer(Duration(seconds: seconds), () {
    timedOut = true;
    stop();
  });
  Future<Map<String, Object?>> capture([Map<String, dynamic>? step]) async {
    guard();
    final request = {
      'session_id': args['session_id'],
      'max_width': maxWidth,
      if (step != null) ...{
        'steps': [step],
        'require_unchanged': true,
        'frame_id': state.view!.id,
      },
    };
    if (step != null) {
      mcpDesktopTools
          .firstWhere((t) => t.name == 'desktop_act')
          .validate(request);
    }
    final meta = await _desktopCall(
      step == null ? 'desktop_frame' : 'desktop_act',
      request,
      session,
      context,
      step == null ? guard : duringAction,
      fromTask: true,
    );
    input = desktop.inputRevision;
    guard();
    return meta;
  }

  Map<String, Object?> report(String status) => {
    'state': status,
    'engine': pair == null ? 'caller' : 'open-skydive',
    'completed_steps': completed,
    'frames': frames,
  };
  try {
    if (android != null && isAndroidControlGoal(goal)) {
      guard();
      if (desktop.state != 'connected' ||
          desktop.display.closed ||
          desktop.display.frameRevision == 0 ||
          session.prompt?.call() != null ||
          session.dialogOpen?.call() == true) {
        throw _noDesktop;
      }
      final view = _DesktopView(desktop, maxWidth);
      final controls = await android.controls(view.width, view.height);
      guard();
      final available =
          !controls.stale &&
          !controls.protected &&
          controls.rows.isNotEmpty &&
          desktop.display.frameRevision == view.revision;
      context.pngBase64 = null;
      return {
        ...report(
          controls.protected
              ? 'handoff'
              : available
              ? 'done'
              : 'needs_action',
        ),
        'engine': 'android-ui',
        if (available) ...{
          'controls': controls.rows,
          'width': view.width,
          'height': view.height,
          'revision': view.revision,
        },
      };
    }
    if (pair == null) {
      final meta = await capture();
      if (android != null) {
        final controls = await android.controls(
          meta['width'] as int,
          meta['height'] as int,
        );
        guard();
        if (controls.protected || controls.stale) {
          state.view = null;
          context.pngBase64 = null;
          return report('handoff');
        }
      }
      return {...meta, ...report('needs_action')};
    }
    final channel = socket = WebSocketChannel.connect(pair.uri);
    await channel.ready.timeout(const Duration(seconds: 5));
    final inbox = StreamIterator(channel.stream);
    Future<Map<String, dynamic>> receive() async {
      if (!await inbox.moveNext()) throw _badPlanner;
      guard();
      final raw = inbox.current;
      if (raw is! String || raw.length > 65536) throw _badPlanner;
      return jsonDecode(raw) as Map<String, dynamic>;
    }

    void send(Map<String, Object?> value) {
      guard();
      channel.sink.add(jsonEncode(value));
    }

    final nonce = _DesktopView._newId();
    send({'nonce': nonce});
    final challenge = await receive().timeout(const Duration(seconds: 5));
    final remote = challenge['nonce'];
    if (challenge['proof'] != pair._proof('server', nonce) ||
        remote is! String ||
        remote.length < 20) {
      throw _badPlanner;
    }
    send({'proof': pair._proof('client', remote)});
    send({
      'goal': goal,
      'limit': limit,
      'seconds': seconds,
      'observe_only': observe,
      'controls': tree,
      if (android != null) 'android': true,
    });
    while (true) {
      final msg = await receive();
      final view = state.view;
      if (msg['op'] == 'finish') {
        var status = msg['state'] as String;
        if (!const {
          'done',
          'needs_action',
          'handoff',
          'timeout',
          'blocked',
          'limit',
        }.contains(status)) {
          throw _badPlanner;
        }
        if (const {'handoff', 'timeout', 'blocked'}.contains(status)) {
          state.view = null;
          context.pngBase64 = null;
          return report(status);
        }
        if (status == 'done' && (view == null || msg['frame_id'] != view.id)) {
          status = 'needs_action';
        }
        final meta = await capture();
        final stillCurrent = meta['revision'] == view?.revision;
        if (android != null && !stillCurrent) {
          final controls = await android.controls(
            meta['width'] as int,
            meta['height'] as int,
          );
          guard();
          if (controls.protected || controls.stale) {
            state.view = null;
            context.pngBase64 = null;
            return report('handoff');
          }
        }
        if (status == 'done' && !snapshot && !stillCurrent) {
          status = 'needs_action';
        }
        return {
          ...meta,
          ...report(status),
          if (androidRows != null &&
              snapshot &&
              stillCurrent &&
              status == 'done')
            'controls': androidRows
          else if (tree &&
              stillCurrent &&
              status == 'done' &&
              msg['controls'] is List)
            'controls': msg['controls'],
        };
      }
      Map<String, dynamic>? step;
      if (msg['op'] == 'act') {
        step = msg['step'] as Map<String, dynamic>;
        if (observe ||
            completed >= limit ||
            view == null ||
            view.id != msg['frame_id'] ||
            !_safePlannerStep(step, goal)) {
          state.view = null;
          context.pngBase64 = null;
          return report('blocked');
        }
      } else if (msg['op'] == 'observe') {
        if (view != null) {
          await Future<void>.delayed(const Duration(milliseconds: 170));
          guard();
          if (desktop.display.frameRevision == view.revision) {
            send({'idle': true});
            continue;
          }
        }
      } else {
        throw _badPlanner;
      }
      final meta = await capture(step);
      if (step != null) completed++;
      final controls = await android?.controls(
        meta['width'] as int,
        meta['height'] as int,
      );
      guard();
      if (controls != null && (controls.protected || controls.stale)) {
        state.view = null;
        context.pngBase64 = null;
        return report('handoff');
      }
      androidRows =
          controls != null &&
              controls.rows.isNotEmpty &&
              desktop.display.frameRevision == meta['revision']
          ? controls.rows
          : null;
      frames++;
      send({
        'android_controls': ?androidRows,
        'frame_id': meta['frame_id'],
        'image': context.pngBase64,
        'width': meta['width'],
        'height': meta['height'],
        'native_width': meta['desktop_width'],
        'native_height': meta['desktop_height'],
      });
      context.pngBase64 = null;
    }
  } catch (error) {
    context.pngBase64 = null;
    state.view = null;
    checkSession();
    context.check();
    if (stopped) return report(timedOut ? 'timeout' : 'stopped');
    if (error is McpToolException) rethrow;
    throw _badPlanner;
  } finally {
    timer.cancel();
    state.stop = null;
    unawaited(socket?.sink.close());
  }
}
