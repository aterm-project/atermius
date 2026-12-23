// Joining a colleague's session, a Server Sync window (`cloud_ssh_join_v1`)
// or a directly connected terminal (`terminal_join_v1`): the waiting state of a
// request, and who is in a shared window with who has the keyboard.
import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../app_controller.dart';
import '../l10n/l10n.dart';
import '../mcp/mcp_ui.dart';
import '../ssh/cloud_ssh.dart';
import 'app_motion.dart';
import 'app_theme.dart';
import 'mcp_ui_protected.dart';

/// Asks to join [window] and waits in the active pane until its starter
/// answers. True once approved; cancelling or leaving withdraws the request.
Future<bool> showCloudSshJoinDialog(
  BuildContext context,
  SharedJoinApi api,
  CloudSshJoinable window,
) async =>
    await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _JoinDialog(api: api, window: window),
    ) ==
    true;

enum _JoinState { waiting, denied, expired, busy, gone }

class _JoinDialog extends StatefulWidget {
  const _JoinDialog({required this.api, required this.window});

  final SharedJoinApi api;
  final CloudSshJoinable window;

  @override
  State<_JoinDialog> createState() => _JoinDialogState();
}

class _JoinDialogState extends State<_JoinDialog> {
  static const _interval = Duration(seconds: 2);
  _JoinState _state = _JoinState.waiting;
  String? _request;
  DateTime _deadline = clock.now().add(const Duration(seconds: 60));
  Timer? _timer;
  bool _disposed = false;
  bool _approved = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
  }

  Future<void> _ask() async {
    try {
      final request = await widget.api.requestJoin(widget.window.sessionId);
      _request = request.id;
      if (_disposed) {
        _withdraw();
        return;
      }
      // The server's clock may differ from this one: never wait longer than
      // a request lives.
      final left = request.expiresAt.difference(clock.now());
      if (left > Duration.zero && left < const Duration(seconds: 60)) {
        _deadline = clock.now().add(left);
      }
      _timer = Timer(_interval, _poll);
    } catch (error) {
      _end(
        error is ApiException && error.statusCode == 429
            ? _JoinState.busy
            : _JoinState.gone,
      );
    }
  }

  Future<void> _poll() async {
    if (_disposed) return;
    CloudSshJoinStatus? status;
    try {
      status = await widget.api.joinStatus(widget.window.sessionId, _request!);
    } on ApiException catch (error) {
      if (error.statusCode == 404) return _end(_JoinState.gone);
    } catch (_) {
      // A dropped link: the next poll, until the request would have expired.
    }
    if (_disposed || !mounted) return;
    switch (status) {
      case CloudSshJoinStatus.approved:
        _approved = true;
        Navigator.pop(context, true);
      case CloudSshJoinStatus.denied:
        _end(_JoinState.denied);
      case CloudSshJoinStatus.expired:
        _end(_JoinState.expired);
      case CloudSshJoinStatus.pending || null:
        if (clock.now().isAfter(_deadline)) return _end(_JoinState.expired);
        _timer = Timer(_interval, _poll);
    }
  }

  void _end(_JoinState state) {
    if (_disposed) return;
    setState(() => _state = state);
  }

  void _withdraw() {
    final request = _request;
    _request = null;
    if (request == null) return;
    unawaited(
      widget.api
          .withdrawJoin(widget.window.sessionId, request)
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (!_approved && _state == _JoinState.waiting) _withdraw();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final waiting = _state == _JoinState.waiting;
    return AlertDialog(
      key: const ValueKey('session-join-dialog'),
      title: Text(l10n.sessionJoinWindow(widget.window.starter)),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (waiting) ...[
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
          ],
          Flexible(
            child: Text(switch (_state) {
              _JoinState.waiting => l10n.sessionJoinWaiting(
                widget.window.starter,
              ),
              _JoinState.denied => l10n.sessionJoinDenied,
              _JoinState.expired => l10n.sessionJoinExpired,
              _JoinState.busy => l10n.sessionJoinBusy,
              _JoinState.gone => l10n.sessionJoinGone,
            }),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('session-join-cancel'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(waiting ? l10n.cancel : l10n.close),
        ),
      ],
    );
  }
}

/// [child] (a session's terminal) with the shared window's
/// participants and requests over its top right corner. Nothing is added
/// while the window is not shared.
class CloudSshSessionOverlay extends StatelessWidget {
  const CloudSshSessionOverlay({
    super.key,
    required this.app,
    required this.tabId,
    required this.child,
  });

  final AppController app;
  final String tabId;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tab = app.terminalTabFor(tabId);
    if (tab == null) return child;
    // The same shape for every terminal tab, so a window becoming shared
    // never remounts its terminal.
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        ValueListenableBuilder<CloudSshRoster?>(
          valueListenable: tab.cloudRoster,
          builder: (context, roster, _) {
            if (roster == null || (!roster.shared && !tab.cloudGuest)) {
              return const SizedBox.shrink();
            }
            return PositionedDirectional(
              top: 8,
              end: 8,
              bottom: 8,
              child: Align(
                alignment: AlignmentDirectional.topEnd,
                child: CloudSshParticipants(
                  roster: roster,
                  attachment: () => app.sharedWindowFor(tabId),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// The compact participants control of one shared window.
class CloudSshParticipants extends StatefulWidget {
  const CloudSshParticipants({
    super.key,
    required this.roster,
    required this.attachment,
  });

  final CloudSshRoster roster;
  final SharedWindowActions? Function() attachment;

  @override
  State<CloudSshParticipants> createState() => _CloudSshParticipantsState();
}

class _CloudSshParticipantsState extends State<CloudSshParticipants> {
  bool _open = false;

  /// A guest asked for the keyboard and nothing came of it yet.
  Timer? _asked;

  @override
  void didUpdateWidget(CloudSshParticipants oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.roster.youControl) {
      _asked?.cancel();
      _asked = null;
    }
  }

  @override
  void dispose() {
    _asked?.cancel();
    super.dispose();
  }

  /// An AI tool never lets anybody in or hands over the keyboard.
  void _act(void Function(SharedWindowActions attachment) action) {
    final attachment = widget.attachment();
    if (attachment != null && !McpUiGuard.active) action(attachment);
  }

  void _askForControl() {
    _act((attachment) => attachment.requestControl());
    setState(() {
      _asked?.cancel();
      _asked = Timer(const Duration(seconds: 60), () {
        if (mounted) setState(() => _asked = null);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final roster = widget.roster;
    final palette = context.palette;
    final guest = !roster.youAreStarter;
    final status = roster.youControl
        ? (roster.participants.length > 1 || guest
              ? l10n.sessionJoinYourKeyboard
              : null)
        : guest
        ? l10n.sessionJoinWatching
        : l10n.sessionJoinKeyboard(roster.controllerName);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: SingleChildScrollView(
        child: McpUiProtected(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Material(
                color: palette.blockFill(2),
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('session-participants'),
                  canRequestFocus: false,
                  onTap: () => setState(() => _open = !_open),
                  // The open list hangs below: a tooltip would cover it, but
                  // a screen reader still needs the name.
                  child: Semantics(
                    tooltip: l10n.sessionJoinParticipants,
                    child: Tooltip(
                      message: _open ? '' : l10n.sessionJoinParticipants,
                      excludeFromSemantics: true,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.group_outlined, size: 16),
                            const SizedBox(width: 4),
                            Text('${roster.participants.length}'),
                            if (status != null) ...[
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  status,
                                  key: const ValueKey('session-status'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (_open) ...[
                const SizedBox(height: 6),
                _panel(context, _list(context)),
              ],
              for (final request in roster.requests) ...[
                const SizedBox(height: 6),
                _panel(context, _request(context, request)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _panel(BuildContext context, Widget child) => Material(
    color: context.palette.blockFill(2),
    borderRadius: BorderRadius.circular(12),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: const EdgeInsets.all(8), child: child),
  );

  Widget _request(BuildContext context, CloudSshRequest request) {
    final l10n = context.l10n;
    return Column(
      key: ValueKey('session-request-${request.id}'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          request.wantsControl
              ? l10n.sessionJoinAsksControl(request.username)
              : l10n.sessionJoinAsksJoin(request.username),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            TextButton(
              key: ValueKey('session-refuse-${request.id}'),
              onPressed: () => _act((a) => a.decide(request.id, allow: false)),
              child: Text(l10n.sessionJoinRefuse),
            ),
            FilledButton(
              key: ValueKey('session-allow-${request.id}'),
              onPressed: () => _act((a) => a.decide(request.id, allow: true)),
              child: Text(l10n.sessionJoinAllow),
            ),
          ],
        ),
      ],
    );
  }

  Widget _list(BuildContext context) {
    final l10n = context.l10n;
    final roster = widget.roster;
    final starter = roster.youAreStarter;
    // As wide as its widest row: names start on one line, actions end on one.
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final person in roster.participants)
            Row(
              key: ValueKey('session-participant-${person.userId}'),
              children: [
                Icon(
                  person.userId == roster.controller
                      ? Icons.keyboard_alt_outlined
                      : Icons.visibility_outlined,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      person.username,
                      if (person.userId == roster.you) l10n.sessionJoinYou,
                      if (person.starter) l10n.sessionJoinStarter,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (starter &&
                    !person.starter &&
                    (widget.attachment()?.canRemove(person.userId) ?? false))
                  IconButton(
                    key: ValueKey('session-remove-${person.userId}'),
                    tooltip: l10n.sessionJoinRemove,
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => _act((a) => a.removeGuest(person.userId)),
                  ),
              ],
            ),
          if (starter && !roster.youControl)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('session-take-control'),
                onPressed: () => _act((a) => a.takeControl()),
                child: Text(l10n.sessionJoinTakeControl),
              ),
            ),
          if (!starter && roster.youControl)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('session-give-back'),
                onPressed: () => _act((a) => a.releaseControl()),
                child: Text(l10n.sessionJoinGiveBack),
              ),
            ),
          if (!starter && !roster.youControl && roster.youMayControl)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(
                key: const ValueKey('session-ask-control'),
                onPressed: _asked == null ? _askForControl : null,
                child: Text(
                  _asked == null
                      ? l10n.sessionJoinAskControl
                      : l10n.sessionJoinAsked,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
