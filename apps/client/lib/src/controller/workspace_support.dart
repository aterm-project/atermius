import 'package:flutter/foundation.dart';

import '../../attachments/attachment_file_saver.dart';
import '../../domain/models.dart';
import '../../l10n/l10n.dart';
import '../../terminal/terminal_tab_session.dart';

const _emitSafeTeamLifecycleTrace = bool.fromEnvironment(
  'ATERMIUS_SAFE_TEAM_LIFECYCLE_TRACE',
  defaultValue: false,
);
String get instanceIdentityRecoveryMessage =>
    currentL10n.theServerSigningKeyDoesntMatch2;
void traceTeamLifecycle(String phase, [Object? error]) {
  if (!_emitSafeTeamLifecycleTrace) return;
  debugPrint(
    'ATERMIUS_TEAM_TRACE:$phase${error == null ? '' : ':${error.runtimeType}'}',
  );
}

int get clientDeviceCapabilityRevision =>
    supportsStreamingAttachmentSave ? 2 : 1;
int get clientMaxRecordSchema => supportsStreamingAttachmentSave ? 2 : 1;
List<int> get clientAttachmentManifestVersions =>
    supportsStreamingAttachmentSave ? const [1, 2] : const [1];
int get clientMaxAttachmentBytes => maxAttachmentBytesForPlatform;

String terminalJoinKey(TerminalTabSession tab) =>
    '${tab.id}:${tab.connectionGeneration}';

const maintenanceConfirmationKey = #atermiusMaintenanceAsked;

/// The view of [host] a terminal pane opens: its default protocol when
/// that is a terminal one, else SSH, else Telnet; a desktop-only Host is
/// returned as given.
HostRecord terminalProtocolView(HostRecord host) {
  if (host.protocol.isTerminal) return host;
  if (host.defaultProtocol.isTerminal) return host.canonical;
  return host.tryForProtocol(HostProtocol.ssh) ??
      host.tryForProtocol(HostProtocol.telnet) ??
      host;
}
