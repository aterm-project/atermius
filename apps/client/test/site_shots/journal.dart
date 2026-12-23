// The connection journal of the Logs picture.
import 'package:aterm_client/terminal/session_log.dart';

/// Rows of the last day or so, newest first.
Future<SessionLogBook> shotJournal() async {
  final storage = MemorySessionLogStorage();
  final rows = [
    for (final (name, address, ago, length, status, failure, end, jump, transcript)
        in <(String, String, int, int?, SessionLogStatus, SessionLogFailure?, SessionLogEndReason?, bool, bool)>[
      ('edge-fra-01', '11', 4, null, SessionLogStatus.connected, null, null, false, true),
      ('db-primary', '21', 12, null, SessionLogStatus.connected, null, null, false, false),
      ('monitoring', '34', 47, 1088, SessionLogStatus.closed, null, SessionLogEndReason.user, false, true),
      ('build-runner', '31', 95, null, SessionLogStatus.failed, SessionLogFailure.network, SessionLogEndReason.error, false, false),
      ('edge-sgp-03', '13', 160, 2475, SessionLogStatus.closed, null, SessionLogEndReason.user, false, true),
      ('db-replica-01', '22', 250, 364, SessionLogStatus.closed, null, SessionLogEndReason.remote, true, false),
      ('vpn-gateway', '35', 330, 132, SessionLogStatus.closed, null, SessionLogEndReason.user, false, false),
      ('staging-web', '33', 1280, null, SessionLogStatus.failed, SessionLogFailure.authentication, SessionLogEndReason.error, false, false),
      ('cache-redis-01', '23', 1425, 741, SessionLogStatus.closed, null, SessionLogEndReason.user, false, false),
    ])
      () {
        final started = DateTime.now().toUtc().subtract(Duration(minutes: ago));
        return SessionLogEntry(
          id: name,
          hostId: name,
          hostName: name,
          endpoint: 'deploy@10.88.20.$address:22',
          protocol: 'ssh',
          startedAt: started,
          connectedAt: status == SessionLogStatus.failed
              ? null
              : started.add(const Duration(seconds: 2)),
          endedAt: length == null ? null : started.add(Duration(seconds: length)),
          status: status,
          failure: failure,
          endReason: end,
          viaJump: jump,
          transcriptSlot: transcript ? ago % 20 : null,
          transcriptBytes: transcript ? 6144 : 0,
          owner: 'other-window',
        );
      }(),
  ];
  await storage.update(
    'index',
    (_) => {
      'entries': [for (final row in rows) row.toJson()],
      // The two open sessions belong to a window that is still running.
      'o': {'other-window': DateTime.now().toUtc().millisecondsSinceEpoch},
    },
  );
  await storage.update('settings', (_) => {'recordTranscripts': true});
  final book = SessionLogBook(storage: storage);
  await book.load();
  return book;
}
