import '../desktop/desktop_session.dart';
import '../domain/known_host.dart';
import '../terminal/connect_progress.dart';
import 'mcp_workspace.dart';

/// Stable IDs for the questions sessions wait on. A question keeps its ID
/// for as long as it is open; a new question (also the same key asked
/// again) gets a new one, so an answer always names one exact question.
abstract final class McpPromptIds {
  static final _ids = Expando<String>('mcp prompt id');
  static int _next = 0;

  static String of(Object question) => _ids[question] ??= 'p${++_next}';
}

const _revokedWarning =
    'KEY WAS REVOKED BEFORE: the user explicitly revoked trust in exactly '
    'this host key earlier. Do not approve unless the user told you, for '
    'this host, to trust it again.';

const _changedKeyWarning =
    'HOST KEY CHANGED: the server presents a different SSH host key than the '
    'one trusted for this host. A reinstalled server does this, and so does '
    'an intercepted connection. Do not approve unless the user told you, for '
    'this host, that the key was replaced.';

const _changedWarning =
    'CERTIFICATE CHANGED: the server presents a different certificate than '
    'the one saved for this host. This is what an intercepted connection '
    'looks like. Do not approve unless the user told you, for this host, '
    'that the certificate was replaced.';

/// An SSH host key review as MCP shows it.
///
/// The key is new for the endpoint, differs from the trusted one ([changed],
/// with the keys trusted now in [savedKeys]) or was revoked before.
McpSessionPrompt mcpSshHostKeyPrompt({
  required Object question,
  required String host,
  required int port,
  required String algorithm,
  required String fingerprint,
  required bool previouslyRevoked,
  required Future<bool> Function(bool approve) answer,
  bool changed = false,
  List<SavedHostKey> savedKeys = const [],
  List<String> legacyAlgorithms = const [],
  bool offline = false,
}) => McpSessionPrompt(
  id: McpPromptIds.of(question),
  kind: 'ssh_host_key',
  details: {
    'title': changed
        ? 'SSH host key changed'
        : previouslyRevoked
        ? 'This SSH host key was revoked before'
        : 'Unknown SSH host key (first connection)',
    'host': host,
    'port': port,
    'key_type': algorithm,
    'fingerprint': fingerprint,
    'key_status': changed
        ? 'changed'
        : previouslyRevoked
        ? 'revoked'
        : 'new',
    'changed': changed,
    if (savedKeys.isNotEmpty)
      'known_fingerprint': [
        for (final saved in savedKeys) saved.fingerprint,
      ].join(' '),
    if (changed && previouslyRevoked) 'revoked_before': true,
    if (legacyAlgorithms.isNotEmpty) 'legacy_algorithms': legacyAlgorithms,
    // The Vault cannot be reached: approving only queues the approval and
    // this connection attempt stops.
    if (offline) 'offline': true,
    'approve_effect': offline
        ? 'The approval is queued until the Vault syncs; this connection attempt stops.'
        : changed
        ? 'The key trusted for this host is replaced by this one and the connection continues.'
        : 'The fingerprint is saved as trusted for this host and the connection continues.',
  },
  warning: changed
      ? _changedKeyWarning
      : previouslyRevoked
      ? _revokedWarning
      : null,
  answer: answer,
);

/// The question a [ConnectProgress] is waiting on, described by [describe]
/// (null for a request type the workspace does not know).
McpSessionPrompt? mcpConnectPrompt(
  ConnectProgress progress,
  McpSessionPrompt? Function(
    ConnectQuestion question,
    Future<bool> Function(bool approve) answer,
  )
  describe,
) {
  final question = progress.question;
  if (question == null) return null;
  Future<bool> answer(bool approve) async {
    if (!identical(progress.question, question)) return false;
    progress.answer(question, approve);
    return true;
  }

  return describe(question, answer) ??
      McpSessionPrompt(
        id: McpPromptIds.of(question),
        kind: 'other',
        details: const {
          'title': 'A question this build cannot describe',
          'note':
              'Read it with ui_snapshot for this session before answering.',
        },
        answer: answer,
      );
}

/// The RDP certificate review of [desktop], if one is open.
McpSessionPrompt? mcpRdpCertificatePrompt(DesktopSession? desktop) {
  final request = desktop?.certificateRequest;
  if (desktop == null || request == null) return null;
  final saved = request.host.rdpCertificateSha256;
  return McpSessionPrompt(
    id: McpPromptIds.of(request),
    kind: 'rdp_certificate',
    details: {
      'title': request.changed
          ? 'RDP certificate fingerprint changed'
          : 'Trust this RDP certificate?',
      'host': request.host.address,
      'port': request.host.port,
      'key_type': 'x509-sha256',
      'fingerprint': request.sha256,
      'key_status': request.changed ? 'changed' : 'new',
      'changed': request.changed,
      'known_fingerprint': ?saved,
      'approve_effect': request.changed
          ? 'The saved certificate fingerprint of this host is replaced and the connection continues.'
          : 'The certificate fingerprint is saved for this host and the connection continues.',
    },
    warning: request.changed ? _changedWarning : null,
    answer: (approve) async {
      if (!identical(desktop.certificateRequest, request) ||
          desktop.savingCertificate) {
        return false;
      }
      if (!approve) {
        desktop.rejectCertificate(request);
        return true;
      }
      return desktop.trustCertificate(request);
    },
  );
}
