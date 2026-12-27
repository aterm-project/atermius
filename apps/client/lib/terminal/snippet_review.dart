import 'dart:typed_data';

import '../crypto/jcs.dart';
import '../domain/models.dart';
import '../domain/snippet_invocation.dart';
import '../l10n/l10n.dart';
import '../ssh/ssh_service.dart';
import 'terminal_tab_session.dart';

/// Only the connected transport and the evidence for this SSH session.
/// Keep the actual transport as [connectionIdentity] across repeated lookups.
class SnippetSession {
  const SnippetSession({
    required this.id,
    required this.host,
    required this.connectionIdentity,
    required this.input,
    required this.execute,
    required this.hasUnresolvedExecOpen,
    required this.credentialFingerprints,
    required this.verifiedHostKeys,
    this.temporaryJumpHostId,
  });

  final String id;
  final HostRecord host;
  final Object connectionIdentity;
  final void Function(String text) input;
  final Future<SshExecResult> Function(
    String command, {
    required SshExecCancellation cancellation,
    required Uint8List? stdinData,
    required String bashUnavailableMarker,
  })
  execute;
  final bool Function() hasUnresolvedExecOpen;
  final Map<String, String> credentialFingerprints;
  final Iterable<VerifiedTerminalHostKey> verifiedHostKeys;
  final String? temporaryJumpHostId;

  static SnippetSession? fromTab(TerminalTabSession? tab) {
    final connection = tab?.connection;
    final host = tab?.host;
    if (tab == null ||
        tab.closed ||
        tab.state != 'connected' ||
        connection == null ||
        host == null) {
      return null;
    }
    return SnippetSession(
      id: tab.id,
      host: host,
      connectionIdentity: connection,
      input: connection.input,
      execute: connection.executeRemoteCommand,
      hasUnresolvedExecOpen: () => connection.hasUnresolvedExecOpen,
      credentialFingerprints: tab.connectionCredentialFingerprints,
      verifiedHostKeys: tab.verifiedHostKeys.values,
      temporaryJumpHostId: tab.temporaryJumpHostId,
    );
  }
}

/// Re-read live records on confirmation, including after async batch checks.
/// A sync may replace an immutable record without changing its contents.
class SnippetReview {
  const SnippetReview({
    required this.sessionFor,
    required this.hostFor,
    required this.snippetFor,
    required this.credentialFor,
  });

  final SnippetSession? Function(String? tabId) sessionFor;
  final HostRecord? Function(String id) hostFor;
  final SnippetRecord? Function(String id) snippetFor;
  final CredentialRecord? Function(String id) credentialFor;

  Iterable<SnippetParameter> _references(SnippetRecord snippet) {
    final names = snippet.arguments
        .map((argument) => argument.parameter)
        .whereType<String>()
        .toSet();
    return snippet.parameters.where(
      (parameter) =>
          parameter.type == SnippetParameterType.credentialSecret &&
          names.contains(parameter.name),
    );
  }

  CredentialRecord? _password(SnippetParameter parameter) {
    final id = parameter.credentialId;
    final credential = id == null ? null : credentialFor(id);
    if (credential == null ||
        credential.kind != AuthKind.password ||
        (credential.secret ?? '').isEmpty) {
      return null;
    }
    return credential;
  }

  PreparedSnippetExecution prepare(
    SnippetRecord snippet, {
    String? terminalTabId,
  }) {
    final session = sessionFor(terminalTabId);
    if (session == null) {
      throw StateError(currentL10n.connectToAnSshHostFirst);
    }
    validateSnippetDefinition(snippet);
    final snapshots = <String, CredentialRecord>{};
    for (final parameter in _references(snippet)) {
      final credential = _password(parameter);
      if (credential == null) {
        throw FormatException(
          currentL10n.credentialReferenceNameIsMissingOr(parameter.name),
        );
      }
      snapshots[credential.id] = credential;
    }
    if (snippet.executionMode == SnippetExecutionMode.script &&
        snippet.body.trim().isEmpty) {
      throw FormatException(currentL10n.snippetScriptIsEmpty);
    }
    final host = session.host;
    return PreparedSnippetExecution(
      snippetId: snippet.id,
      terminalTabId: session.id,
      connectionIdentity: session.connectionIdentity,
      hostId: host.id,
      hostName: host.name,
      endpoint: host.endpoint,
      shell: snippet.shell,
      hostSnapshot: canonicalJson(host.toJson()),
      definitionSnapshot: canonicalJson(snippet.toJson()),
      credentialSnapshots: snapshots,
    );
  }

  SnippetInvocationPreview preview(
    SnippetRecord snippet, {
    Map<String, String> values = const {},
  }) => previewSnippetInvocation(
    snippet,
    values: values,
    credentialParametersAvailable: {
      for (final parameter in _references(snippet))
        if (_password(parameter) != null) parameter.name,
    },
  );

  SnippetSession requireSession(
    PreparedSnippetExecution prepared,
    String error,
  ) {
    final session = sessionFor(prepared.terminalTabId);
    final saved = hostFor(prepared.hostId);
    if (session == null ||
        session.id != prepared.terminalTabId ||
        !identical(session.connectionIdentity, prepared.connectionIdentity) ||
        session.host.id != prepared.hostId ||
        session.host.name != prepared.hostName ||
        session.host.endpoint != prepared.endpoint ||
        canonicalJson(session.host.toJson()) != prepared.hostSnapshot ||
        saved == null ||
        canonicalJson(saved.toJson()) != prepared.hostSnapshot) {
      throw StateError(error);
    }
    return session;
  }

  void requireDefinition(
    SnippetRecord snippet,
    PreparedSnippetExecution prepared,
    String error,
  ) {
    final current = snippetFor(prepared.snippetId);
    if (snippet.id != prepared.snippetId ||
        current == null ||
        canonicalJson(current.toJson()) != prepared.definitionSnapshot ||
        canonicalJson(snippet.toJson()) != prepared.definitionSnapshot) {
      throw StateError(error);
    }
  }

  /// Preflight needs only the parameter names. Only the dispatch path copies
  /// the corresponding secrets into its short-lived input map.
  Iterable<({String name, CredentialRecord credential})> reviewedCredentials(
    SnippetRecord snippet,
    PreparedSnippetExecution prepared,
    String error,
  ) sync* {
    for (final parameter in _references(snippet)) {
      final reviewed = prepared.credentialSnapshot(parameter.credentialId!);
      final current = _password(parameter);
      if (reviewed == null ||
          current == null ||
          canonicalJson(current.toJson()) != canonicalJson(reviewed.toJson())) {
        throw StateError(error);
      }
      yield (name: parameter.name, credential: reviewed);
    }
  }
}
