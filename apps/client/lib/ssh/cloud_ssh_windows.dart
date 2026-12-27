import 'package:uuid/uuid.dart';

import '../api/api_client.dart';
import '../crypto/jcs.dart';
import '../domain/host_credential.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import 'cloud_ssh.dart';
import 'ssh_service.dart';

typedef CloudSshConnect = Future<CloudSshSession> Function(
  Future<bool> Function(HostRecord, String algorithm, String fingerprint)
  verify,
);

/// Host selection and authenticated creation of a server-held SSH window.
/// Reusing an existing window never requires sending login material again.
class CloudSshWindows {
  const CloudSshWindows({
    required this.savedHost,
    required this.latestHost,
    required this.resolveCredential,
  });

  final HostRecord? Function(String id) savedHost;
  final HostRecord Function(HostRecord host) latestHost;
  final HostCredentialResolution Function(HostRecord host) resolveCredential;

  bool canStart(HostRecord host) {
    // A saved host that lost its SSH view must not use an older copy.
    final saved = (savedHost(host.id) ?? host).tryForProtocol(HostProtocol.ssh);
    return saved != null &&
        saved.protocol == HostProtocol.ssh &&
        saved.jumpHostId == null &&
        saved.portForwardProfiles.isEmpty &&
        resolveCredential(saved).credential?.certificate == null;
  }

  HostRecord joinHost(String id, String name) =>
      savedHost(id)?.tryForProtocol(HostProtocol.ssh) ??
      HostRecord(id: id, name: name, address: 'cloud');

  // Concurrent opens on separate devices must converge on the same ID.
  static String sharedId(String accountId, String vaultId, String hostId) =>
      const Uuid().v5(
        Namespace.url.value,
        'atermius-server-sync|$accountId|$vaultId|$hostId',
      );

  static CloudSshSession? find(
    Iterable<CloudSshSession> windows,
    String hostId, {
    String? sessionId,
  }) => windows
      .where(
        (window) =>
            window.hostId == hostId &&
            (sessionId == null || window.id == sessionId),
      )
      .firstOrNull;

  /// Capture both records before host-key review. The synchronized verifier
  /// may retry, so probe and revalidate on every attempt.
  Future<CloudSshSession> start({
    required CloudSshApi cloud,
    required String id,
    required HostRecord host,
    required bool Function() current,
    required Future<CloudSshSession> Function(CloudSshConnect) verified,
  }) {
    final resolution = resolveCredential(host);
    final credential = resolution.credential;
    if (credential == null) throw StateError(resolution.connectionError);
    final hostSnapshot = canonicalJson(host.toJson());
    final credentialSnapshot = canonicalJson(credential.toJson());
    return verified((verify) async {
      final key = await cloud.probe(host);
      if (!current()) throw const SshConnectCancelledException();
      final algorithm = key['algorithm'] as String;
      final fingerprint = key['fingerprint'] as String;
      if (!await verify(host, algorithm, fingerprint)) {
        throw const SshHostKeyVerificationException(SshHostKeyFailure.rejected);
      }
      if (!current()) throw const SshConnectCancelledException();
      final latestCredential = resolveCredential(host).credential;
      if (canonicalJson(latestHost(host).toJson()) != hostSnapshot ||
          latestCredential == null ||
          canonicalJson(latestCredential.toJson()) != credentialSnapshot) {
        throw StateError(currentL10n.theWorkspaceChanged);
      }
      try {
        return await cloud.start(
          id: id,
          host: host,
          credential: credential,
          fingerprint: fingerprint,
          windowName:
              '${host.name} · ${DateTime.now().toLocal().toIso8601String().substring(11, 19)}',
        );
      } on ApiException catch (error) {
        if (error.code == 'CLOUD_SSH_EXISTS') {
          final windows = await cloud.list();
          if (!current()) throw const SshConnectCancelledException();
          final existing = find(windows, host.id, sessionId: id);
          if (existing != null) return existing;
        }
        if (error.statusCode != 404) rethrow;
        throw StateError(currentL10n.cloudSshHostNeedsSync);
      }
    });
  }
}

typedef ListJoinableSessions = Future<List<CloudSshJoinable>> Function();

/// One disabled transport must not hide the other. Report a refusal when
/// neither offered transport answered, even if the other was unavailable.
Future<List<CloudSshJoinable>> listJoinableSessions({
  ListJoinableSessions? hosted,
  ListJoinableSessions? direct,
}) async {
  ApiException? refused;
  var answered = false;
  Future<List<CloudSshJoinable>> read(ListJoinableSessions list) async {
    try {
      final windows = await list();
      answered = true;
      return windows;
    } on ApiException catch (error) {
      if (error.statusCode != 404 && error.statusCode != 503) rethrow;
      refused = error;
      return const [];
    }
  }

  final lists = await Future.wait([
    if (hosted != null) read(hosted),
    if (direct != null) read(direct),
  ]);
  if (!answered && refused != null) throw refused!;
  return CloudSshJoinable.merged(
    lists.firstOrNull ?? const [],
    lists.length > 1 ? lists[1] : const [],
  );
}
