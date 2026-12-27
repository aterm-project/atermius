import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../domain/sftp_entries.dart';
import '../domain/sftp_transfer.dart';
import '../l10n/l10n.dart';
import '../ssh/ssh_service.dart' show SshConnection;
import '../terminal/terminal_tab_session.dart';
import 'dart_sftp_text_file_system.dart';
import 'sftp_text_editor_service.dart';

typedef _Session = ({TerminalTabSession tab, SshConnection connection});

/// Tab-scoped SFTP operations. Concurrent callers share the tab's opening
/// channel, but a reconnect must never inherit the old channel or its results.
class SftpSessionService {
  const SftpSessionService({
    required this.tabFor,
    required this.isTabOpen,
    required this.onChanged,
    required this.onNotice,
    required this.onError,
    required this.friendlyError,
    required this.saveFile,
  });

  final TerminalTabSession? Function(String? id) tabFor;
  final bool Function(TerminalTabSession tab) isTabOpen;
  final void Function() onChanged;
  final void Function(String message) onNotice;
  final void Function(String message) onError;
  final String Function(Object error) friendlyError;
  final Future<bool> Function({
    required String fileName,
    required String mediaType,
    required Uint8List bytes,
  })
  saveFile;

  _Session _session(String? id) {
    final tab = tabFor(id);
    final connection = tab?.connection;
    if (tab == null || tab.closed || connection == null) {
      throw StateError(currentL10n.connectToAnSshHostFirst);
    }
    return (tab: tab, connection: connection);
  }

  bool _isOpen(_Session session) =>
      isTabOpen(session.tab) &&
      identical(session.tab.connection, session.connection);

  Future<SftpClient> _client(_Session session) async {
    final tab = session.tab;
    if (!_isOpen(session)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    final existing = tab.sftp;
    if (existing != null) return existing;
    final pending = tab.sftpOpening ??= session.connection.client.sftp();
    late final SftpClient sftp;
    try {
      sftp = await pending;
    } catch (_) {
      if (identical(tab.sftpOpening, pending)) tab.sftpOpening = null;
      rethrow;
    }
    if (!_isOpen(session)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    tab.sftp ??= sftp;
    tab.sftpOpening = null;
    return tab.sftp!;
  }

  Future<void> _refresh(_Session session, String path) async {
    final tab = session.tab;
    final nextPath = path.isEmpty ? '/' : path;
    final entries = visibleSftpEntries(
      await (await _client(session)).listdir(nextPath),
    );
    if (!_isOpen(session)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    tab.sftpEntries = entries;
    tab.sftpPath = nextPath;
    onChanged();
  }

  Future<void> makeSftpDirectory(String name, {String? sessionId}) async {
    final safeName = name.trim();
    if (!isSafeSftpBasename(safeName)) {
      throw FormatException(currentL10n.invalidFolderNameFormat);
    }
    final session = _session(sessionId);
    final tab = session.tab;
    final directory = tab.sftpPath;
    await (await _client(session)).mkdir(sftpChildPath(directory, safeName));
    await _refresh(session, directory);
  }

  Future<SftpTextSaveResult> saveSftpTextFile(
    SftpTextDocument document,
    String text, {
    Uint8List? expectedRemoteBytes,
    String? saveAsName,
    String? sessionId,
  }) async {
    final documentSessionId = document.sessionId;
    if (sessionId != null &&
        documentSessionId != null &&
        sessionId != documentSessionId) {
      throw StateError(currentL10n.theSftpDocumentBelongsToA);
    }
    final session = _session(documentSessionId ?? sessionId);
    final tab = session.tab;
    final service = await _editor(session);
    if (!_isOpen(session)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    final result = saveAsName == null
        ? await service.save(
            document,
            text,
            expectedRemoteBytes: expectedRemoteBytes,
          )
        : await service.saveAs(
            sftpChildPath(tab.sftpPath, saveAsName),
            text,
            permissionBits: document.permissionBits,
          );
    if (!_isOpen(session)) {
      if (result is SftpTextSaveSuccess) result.document.dispose();
      if (result is SftpTextRemoteChanged) result.latestDocument.dispose();
      throw StateError(currentL10n.sshSessionClosed);
    }
    if (result is SftpTextSaveSuccess) {
      onNotice(
        result.permissionRestoreFailed
            ? currentL10n.savedNameButCouldntConfirmThe(result.document.name)
            : currentL10n.savedName(result.document.name),
      );
      try {
        await _refresh(session, tab.sftpPath);
      } catch (error) {
        // The atomic remote replacement has already succeeded. Do not turn a
        // subsequent directory refresh error into a false save failure.
        onError(currentL10n.theFileWasSavedButThe(friendlyError(error)));
      }
    }
    return result;
  }

  Future<SftpTextEditorService> _editor(_Session session) async {
    final sftp = await _client(session);
    final handshake = await sftp.handshake;
    if (!_isOpen(session)) {
      throw StateError(currentL10n.sshSessionClosed);
    }
    if (!supportsSftpExclusiveCreate(handshake.version)) {
      throw StateError(currentL10n.theSftpServerVersionIsBelow);
    }
    final supportsAtomicReplace =
        handshake.extensions['posix-rename@openssh.com'] == '1';
    return SftpTextEditorService(
      filesystem: DartSftpTextFileSystem(
        sftp,
        supportsAtomicReplaceExtension: supportsAtomicReplace,
      ),
      sessionId: session.tab.id,
    );
  }

  Future<void> downloadSftpFile(
    String name, {
    String? sessionId,
    String? remotePath,
    int? maximumBytes,
  }) async {
    if (remotePath != null &&
        (remotePath.isEmpty ||
            remotePath.length > 4096 ||
            containsSftpControlCharacters(remotePath))) {
      throw FormatException(currentL10n.invalidRemoteFilePathFormat);
    }
    if (maximumBytes != null &&
        (maximumBytes < 1 || maximumBytes > 16 * 1024 * 1024)) {
      throw FormatException(currentL10n.invalidCompatibleDownloadSizeLimit);
    }
    if (!isSafeSftpBasename(name)) {
      throw FormatException(currentL10n.invalidRemoteFileNameFormat);
    }
    final session = _session(sessionId);
    final tab = session.tab;
    final remote = await (await _client(session))
        .open(remotePath ?? sftpChildPath(tab.sftpPath, name));
    late Uint8List bytes;
    try {
      bytes = await remote.readBytes(
        length: maximumBytes == null ? null : maximumBytes + 1,
      );
    } finally {
      await remote.close();
    }
    if (maximumBytes != null && bytes.length > maximumBytes) {
      bytes.fillRange(0, bytes.length, 0);
      throw FormatException(
        currentL10n.compatibleSftpDownloadsOnlySupportFiles,
      );
    }
    if (!_isOpen(session)) {
      bytes.fillRange(0, bytes.length, 0);
      throw StateError(currentL10n.sshSessionClosed);
    }
    await saveFile(
      fileName: name,
      mediaType: 'application/octet-stream',
      bytes: bytes,
    );
  }
}
