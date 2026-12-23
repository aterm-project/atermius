// One authenticated WebSocket of a terminal collaboration room.
import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

const terminalJoinMessageBytes = 64 * 1024;
const _maxWebSocketMessageBytes = terminalJoinMessageBytes;
const _maxWebSocketBufferedBytes = 128 * 1024;
const _webSocketBufferPollInterval = Duration(milliseconds: 20);
const _handshakeTimeout = Duration(seconds: 10);

/// The server sends something at least every five seconds. Counted in turns of
/// a timer, so a sleeping device or a frozen page does not count as silence.
const _silenceCheck = Duration(seconds: 5);
const _silentChecks = 4;

void _validateTicket(String ticket) {
  if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(ticket)) {
    throw const FormatException('Invalid terminal collaboration ticket.');
  }
}

/// The socket reads the server's `authenticated` answer itself; everything
/// after it goes to [onMessage], one message at a time.
class TerminalJoinSocket {
  TerminalJoinSocket({
    required this.channel,
    required this.sessionId,
    required this.role,
    this.expectedLeaseId,
    this.expectedControlEpoch,
    required this.bufferedAmount,
    required this.uplinkWaitTimeout,
    required this.onMessage,
    required this.onDone,
  });

  final WebSocketChannel channel;
  final String sessionId;
  final String role;
  final String? expectedLeaseId;
  final int? expectedControlEpoch;
  final int? Function() bufferedAmount;
  final Duration uplinkWaitTimeout;
  final Future<void> Function(Map<String, dynamic>) onMessage;
  final void Function() onDone;
  final Completer<void> _authenticated = Completer<void>();
  final Completer<void> _done = Completer<void>();
  bool _isAuthenticated = false;
  bool _closing = false;
  Future<void>? _closeFuture;
  Timer? _silence;
  int _quiet = 0;

  /// Why the server closed the socket, once [done].
  String? get closeReason => channel.closeReason;

  bool get isAuthenticated => _isAuthenticated && !_closing;
  Future<void> get authenticated => _authenticated.future;
  Future<void> get done => _done.future;

  Future<void> authenticate(String ticket) async {
    _validateTicket(ticket);
    try {
      await channel.ready.timeout(_handshakeTimeout);
      // Attach the reader before sending the one-use ticket so a fast server
      // acknowledgement cannot race subscription setup.
      unawaited(_readMessages());
      channel.sink.add(jsonEncode({'type': 'authenticate', 'ticket': ticket}));
      await _authenticated.future.timeout(_handshakeTimeout);
      // An acknowledgement and EOF can already be queued in the same socket
      // turn. Give the reader one event-loop turn to observe that EOF before
      // returning a session that appears authenticated but is already dead.
      await Future<void>.delayed(Duration.zero);
      if (!isAuthenticated || _done.isCompleted) {
        throw StateError(
          'Terminal collaboration socket closed immediately after authentication.',
        );
      }
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> send(String text) async {
    final messageBytes = utf8.encode(text).length;
    if (!isAuthenticated || messageBytes > _maxWebSocketMessageBytes) {
      throw StateError('Terminal collaboration socket is not writable.');
    }

    var queuedBytes = bufferedAmount();
    // Native platforms do not expose WebSocket bufferedAmount. The default
    // conditional implementation returns null there, preserving their
    // existing WebSocketChannel send path.
    if (queuedBytes == null) {
      channel.sink.add(text);
      return;
    }

    final wait = Stopwatch()..start();
    while (true) {
      if (!isAuthenticated) {
        throw StateError('Terminal collaboration socket is not writable.');
      }
      if (queuedBytes == null) {
        throw StateError(
          'Terminal collaboration uplink buffer is unavailable.',
        );
      }
      if (queuedBytes < 0) {
        throw StateError('Terminal collaboration uplink buffer is invalid.');
      }
      if (queuedBytes <= _maxWebSocketBufferedBytes - messageBytes) break;
      final remaining = uplinkWaitTimeout - wait.elapsed;
      if (remaining <= Duration.zero) {
        throw StateError(
          'Terminal collaboration uplink remained backpressured.',
        );
      }
      await Future<void>.delayed(
        remaining < _webSocketBufferPollInterval
            ? remaining
            : _webSocketBufferPollInterval,
      );
      queuedBytes = bufferedAmount();
      if (queuedBytes == null) {
        // Once a measurable browser channel becomes unavailable, fail closed
        // instead of silently reverting to an unbounded write path.
        throw StateError(
          'Terminal collaboration uplink buffer is unavailable.',
        );
      }
    }
    if (!isAuthenticated) {
      throw StateError('Terminal collaboration socket is not writable.');
    }
    channel.sink.add(text);
  }

  Future<void> _readMessages() async {
    try {
      await for (final raw in channel.stream) {
        if (raw is! String ||
            utf8.encode(raw).length > _maxWebSocketMessageBytes) {
          throw const FormatException(
            'Invalid terminal collaboration message.',
          );
        }
        _quiet = 0;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException(
            'Invalid terminal collaboration message.',
          );
        }
        if (!_isAuthenticated) {
          final expectedFields = role == 'controller'
              ? const {
                  'type',
                  'role',
                  'session_id',
                  'lease_id',
                  'control_epoch',
                }
              : const {'type', 'role', 'session_id'};
          if (decoded.keys.toSet().length != expectedFields.length ||
              !decoded.keys.toSet().containsAll(expectedFields) ||
              decoded['type'] != 'authenticated' ||
              decoded['role'] != role ||
              decoded['session_id'] != sessionId ||
              (role == 'controller' &&
                  (expectedLeaseId == null ||
                      expectedControlEpoch == null ||
                      decoded['lease_id'] != expectedLeaseId ||
                      decoded['control_epoch'] != expectedControlEpoch))) {
            throw const FormatException(
              'Terminal collaboration authentication acknowledgement is invalid.',
            );
          }
          _isAuthenticated = true;
          _silence = Timer.periodic(_silenceCheck, (_) {
            if (++_quiet < _silentChecks) return;
            // The link died without a word. Closing it properly would wait
            // for an answer as well, so the owner hears of it now.
            unawaited(close());
            onDone();
          });
          if (!_authenticated.isCompleted) _authenticated.complete();
          continue;
        }
        if (decoded['type'] != 'alive') await onMessage(decoded);
      }
      if (!_closing) {
        throw const FormatException('Terminal collaboration socket closed.');
      }
    } on Object catch (error, stackTrace) {
      if (!_authenticated.isCompleted) {
        _authenticated.completeError(error, stackTrace);
      }
      if (!_closing) {
        _closing = true;
        try {
          await channel.sink.close(1002, 'Invalid collaboration message');
        } on Object {
          // The remote may already have closed the socket.
        }
      }
    } finally {
      _isAuthenticated = false;
      _silence?.cancel();
      onDone();
      if (!_done.isCompleted) _done.complete();
    }
  }

  Future<void> close() => _closeFuture ??= _close();

  Future<void> _close() async {
    if (_closing) {
      await _done.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      return;
    }
    _closing = true;
    _isAuthenticated = false;
    _silence?.cancel();
    if (!_authenticated.isCompleted) {
      _authenticated.completeError(
        StateError(
          'Terminal collaboration socket closed before authentication.',
        ),
      );
    }
    try {
      await channel.sink
          .close(1000, 'Collaboration session closed')
          .timeout(const Duration(seconds: 2));
    } on Object {
      // Close is best effort, and secret clearing does not depend on a peer.
    }
    if (!_done.isCompleted) _done.complete();
  }
}
