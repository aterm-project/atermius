import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as paths;

import '../attachments/attachment_file_saver_model.dart';
import '../domain/sftp_entries.dart';
import '../domain/models.dart' show HostRecord;
import 'peer_file_copy.dart';
import '../sftp/external_edit_manager.dart';
import '../sftp/external_edit_platform.dart';
import '../sftp/local_download_target.dart';
import '../sftp/remote_file_operations.dart';
import 'local_profile_sftp_controller.dart';
import 'scp_transfer_activity.dart';
import 'scp_transfer_service.dart';
import 'ssh_service.dart';
import '../l10n/l10n.dart';

export '../sftp/remote_file_operations.dart'
    show
        RemoteFileOperationException,
        RemoteFileOperationError,
        RemoteTreePlan,
        RemoteTreeEntryKind;

/// Maximum number of local files accepted from one drop.
const fileManagerMaxDroppedFiles = 64;

enum RemoteFileClipboardMode { copy, cut }

/// Shared only by file tabs in the same open workspace.
class RemoteFileExchange extends ValueNotifier<RemoteFileClipboard?> {
  RemoteFileExchange() : super(null);
}

@immutable
class RemoteFileClipboard {
  const RemoteFileClipboard._({
    required this.owner,
    required this.path,
    required this.name,
    required this.directory,
    required this.mode,
  });

  final FileWorkspaceController owner;
  String get sessionId => owner.sftp.sessionId;
  final String path;
  final String name;
  final bool directory;
  final RemoteFileClipboardMode mode;
  String get parent => paths.posix.dirname(path);
}

enum RemoteFileActivityKind { copy, move, delete, upload, download }

/// One running file-manager job, shown in the file tab's bottom bar.
class RemoteFileActivity extends ChangeNotifier {
  RemoteFileActivity._(this.kind, this.name, {this.count = 1});

  final RemoteFileActivityKind kind;

  /// Untrusted remote/local basename, for display only.
  String name;
  final int count;
  int index = 0;
  int done = 0;
  int total = 0;
  final _cancellation = RemoteFileCancellation();
  final _progressClock = Stopwatch()..start();
  int _lastProgressMs = -50;
  SshTransferCancellation? _transfer;
  bool get isCancelled => _cancellation.isCancelled;
  bool get canCancel =>
      !_cancellation.isCancelled && (_transfer?.canCancel ?? true);
  double? get fraction => total <= 0 ? null : (done / total).clamp(0, 1);

  void cancel() {
    if (!canCancel) return;
    _cancellation.cancel();
    _transfer?.cancel();
    notifyListeners();
  }

  void _progress(int done, int total) {
    this.done = done;
    this.total = total;
    final now = _progressClock.elapsedMilliseconds;
    if (done == 0 || done >= total || now - _lastProgressMs >= 50) {
      _lastProgressMs = now;
      notifyListeners();
    }
  }
}

/// A local file chosen by OS/browser drop. [open] streams it lazily; nothing
/// is read into memory up front.
class LocalUploadSource {
  const LocalUploadSource({
    required this.name,
    required this.length,
    required this.open,
  });

  final String name;
  final int length;
  final Stream<Uint8List> Function() open;
}

enum UploadConflictChoice { keepBoth, replace, skip, cancel }

enum RemoteFileConflictChoice { keepBoth, replace, skip, cancel }

class UploadSummary {
  const UploadSummary(this.uploaded, this.skipped, this.failed);
  final int uploaded, skipped, failed;
}

/// Streams one local file to an exclusive-created remote path.
typedef RemoteFileUploader = Future<void> Function({
  required String remotePath,
  required Stream<Uint8List> source,
  required int size,
  required SshTransferCancellation cancellation,
  required void Function(SshTransferProgress progress) onProgress,
});

/// Streams one remote regular file into a local writer (commits or aborts
/// it) and returns the byte count.
typedef RemoteFileDownloader = Future<int> Function({
  required String remotePath,
  required AttachmentStreamingSaveWriter destination,
  required SshTransferCancellation cancellation,
  required void Function(SshTransferProgress progress) onProgress,
});

/// A file tab owns its browsing state and SFTP channel, never its SSH owner.
final class FileWorkspaceController extends ChangeNotifier {
  FileWorkspaceController({
    required this.connection,
    required this.protocol,
    String initialPath = '/',
    LocalProfileSftpTransportFactory? transportFactory,
    this.uploader,
    this.downloader,
    this.host,
    RemoteFileExchange? exchange,
    ExternalEditPlatform? externalEditPlatform,
    this._externalEditFileSystem,
  }) : exchange = exchange ?? RemoteFileExchange(),
       _path = _absolutePath('/', initialPath),
       _externalEditPlatform =
           externalEditPlatform ?? createDefaultExternalEditPlatform(),
       sftp = LocalProfileSftpController(
         connection: connection,
         transportFactory: transportFactory,
       ) {
    this.exchange.addListener(notifyListeners);
  }

  final RemoteFileExchange exchange;
  final HostRecord? host;
  final SshConnection connection;
  final SshTransferProtocol protocol;
  final LocalProfileSftpController sftp;

  /// Test seam; defaults to the exclusive-create SFTP streaming upload on
  /// this controller's own SSH connection.
  final RemoteFileUploader? uploader;

  /// Test seam; defaults to the tab's own protocol (SFTP or SCP) on this
  /// controller's own SSH connection.
  final RemoteFileDownloader? downloader;
  String _path;
  String get path => _path;
  List<SftpName> entries = const [];
  SftpName? selected;
  bool loading = false;
  String? error;
  bool _closed = false;
  Future<void>? _closing;
  int _generation = 0;
  bool get isClosed => _closed;
  Future<void>? _peerCopyDone;
  Future<void>? _backgroundTransferDone;

  bool sharesFilesystem(FileWorkspaceController other) {
    if (identical(connection, other.connection)) return true;
    final endpoint = host;
    if (endpoint == null ||
        endpoint.id != other.host?.id ||
        endpoint.endpoint != other.host?.endpoint ||
        connection.client.username != other.connection.client.username) {
      return false;
    }
    final key = connection.client.verifiedHostKey;
    return key != null &&
        listEquals(key, other.connection.client.verifiedHostKey);
  }

  RemoteFileClipboard? get clipboard {
    final clip = exchange.value;
    return clip?.mode == RemoteFileClipboardMode.cut && clip?.owner != this
        ? null
        : clip;
  }

  RemoteFileActivity? _currentActivity;
  // Completes when no activity runs: [close] waits on it, so a cancelled
  // Replace can still rename its backup into place before SFTP closes.
  Completer<void>? _activityIdle;
  RemoteFileActivity? get _activity => _currentActivity;
  set _activity(RemoteFileActivity? value) {
    _currentActivity = value;
    if (value != null) {
      _activityIdle ??= Completer<void>();
    } else {
      _activityIdle?.complete();
      _activityIdle = null;
    }
  }

  RemoteFileActivity? get activity => _activity;
  bool get busy => _activity != null;
  bool get canMoveToWindow =>
      !_closed && !busy && !loading && _externalEdits?.hasLocalCopies != true;

  final ExternalEditPlatform? _externalEditPlatform;
  final ExternalEditRemoteFileSystem? _externalEditFileSystem;
  ExternalEditManager? _externalEdits;

  /// External-application edits bound to this tab's own SFTP session; closed
  /// (watchers stopped, owned copies deleted, nothing uploaded) with the tab.
  ExternalEditManager get externalEdits =>
      _externalEdits ??= ExternalEditManager(
        sessionId: sftp.sessionId,
        remote: _externalEditFileSystem ?? sftp.externalEditFileSystem,
        platform: _externalEditPlatform,
        isOpen: () => !_closed && !sftp.isClosed,
        currentSessionId: () => sftp.sessionId,
      );

  Future<void> navigate(String path, {String? selectName}) async {
    if (_closed) return;
    final generation = ++_generation;
    loading = true;
    error = null;
    selected = null;
    notifyListeners();
    try {
      final target = _absolutePath(_path, path);
      final result = await sftp.listDirectory(target);
      if (_closed || generation != _generation) return;
      _path = target;
      entries = result;
      if (selectName != null) {
        selected = result.where((e) => e.filename == selectName).firstOrNull;
      }
    } catch (failure) {
      if (_closed || generation != _generation) return;
      error = protocol == SshTransferProtocol.scp
          ? currentL10n.scpFileListingRequiresTheSftp
          : fileWorkspaceErrorText(failure);
    } finally {
      if (!_closed && generation == _generation) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh({String? selectName}) =>
      navigate(_path, selectName: selectName);

  Future<void> enter(SftpName entry) {
    if (entry.attr.isDirectory != true) return Future.value();
    return navigate(sftpChildPath(_path, entry.filename));
  }

  Future<void> up() => navigate(paths.posix.dirname(_path));

  static String _absolutePath(String parent, String path) {
    if (path.isEmpty ||
        path.length > 4096 ||
        containsSftpControlCharacters(path)) {
      throw FormatException(currentL10n.invalidRemoteFolderPath);
    }
    return paths.posix.normalize(paths.posix.join(parent, path));
  }

  void select(SftpName? entry) {
    if (_closed) return;
    selected = entry;
    notifyListeners();
  }

  /// Full remote path of a listed entry in the current folder.
  String entryPath(SftpName entry) => sftpChildPath(_path, entry.filename);

  // ---------------------------------------------------------------- clipboard

  void copyToClipboard(SftpName entry) =>
      _setClipboard(entry, RemoteFileClipboardMode.copy);

  void cutToClipboard(SftpName entry) =>
      _setClipboard(entry, RemoteFileClipboardMode.cut);

  void _setClipboard(SftpName entry, RemoteFileClipboardMode mode) {
    if (_closed) return;
    exchange.value = RemoteFileClipboard._(
      owner: this,
      path: entryPath(entry),
      name: entry.filename,
      directory: entry.attr.isDirectory == true,
      mode: mode,
    );
  }

  void clearClipboard() {
    exchange.value = null;
  }

  /// Whether the clipboard can be pasted into [directory] of this tab.
  bool canPasteInto(String directory) {
    final clip = clipboard;
    if (clip == null || _closed || busy) return false;
    if (clip.owner.isClosed) return false;
    if (clip.owner != this) {
      return clip.mode == RemoteFileClipboardMode.copy &&
          !clip.owner.busy &&
          !(sharesFilesystem(clip.owner) &&
              clip.directory &&
              isSameOrDescendantPath(directory, clip.path));
    }
    if (clip.directory && isSameOrDescendantPath(directory, clip.path)) {
      return false;
    }
    // Cutting into the folder it already lives in is a no-op.
    return !(clip.mode == RemoteFileClipboardMode.cut &&
        clip.parent == directory);
  }

  /// Pastes the clipboard into [directory] (captured by the caller before any
  /// awaited UI). A collision is replaced only after [onConflict] explicitly
  /// chooses replacement; [keepBoth] remains a compatibility callback.
  /// Cut clears the clipboard only after the move succeeded.
  Future<String?> paste(
    String directory, {
    Future<bool> Function(String name)? keepBoth,
    Future<RemoteFileConflictChoice> Function(String name)? onConflict,
  }) async {
    final clip = clipboard;
    if (clip == null || clip.owner != this || !canPasteInto(directory)) {
      return null;
    }
    final operations = await sftp.fileOperations();
    var name = clip.name;
    var overwrite = false;
    if (await operations.exists(sftpChildPath(directory, name))) {
      if (_closed) return null;
      final choice = await _conflict(name, keepBoth, onConflict);
      if (_closed ||
          choice == RemoteFileConflictChoice.cancel ||
          choice == RemoteFileConflictChoice.skip) {
        return null;
      }
      overwrite = choice == RemoteFileConflictChoice.replace;
      if (!overwrite) name = await operations.availableName(directory, name);
    }
    if (!identical(clipboard, clip)) return null;
    final String result;
    if (clip.mode == RemoteFileClipboardMode.cut) {
      result = await _runActivity(
        RemoteFileActivityKind.move,
        clip.name,
        (_) =>
            operations.move(clip.path, directory, name, overwrite: overwrite),
      );
      if (identical(clipboard, clip)) clearClipboard();
    } else {
      final plan = await operations.planCopy(clip.path);
      final copier = await sftp.copierFrom(
        sftp,
        route: FileCopyRoute.local,
        destinationHost: host,
        sameFilesystem: true,
        onFallback: () {},
      );
      result = await _runActivity(
        RemoteFileActivityKind.copy,
        clip.name,
        (activity) => operations.copy(
          plan,
          clip.path,
          directory,
          name,
          overwrite: overwrite,
          copyFile: copier,
          cancellation: activity._cancellation,
          onProgress: (p) => activity._progress(p.done, p.total),
        ),
      );
    }
    if (!_closed && directory == _path) {
      await refresh(selectName: paths.posix.basename(result));
    }
    return result;
  }

  static Future<RemoteFileConflictChoice> _conflict(
    String name,
    Future<bool> Function(String)? keepBoth,
    Future<RemoteFileConflictChoice> Function(String)? onConflict,
  ) async => onConflict != null
      ? onConflict(name)
      : await keepBoth?.call(name) == true
      ? RemoteFileConflictChoice.keepBoth
      : RemoteFileConflictChoice.cancel;

  Future<int> entryPermissions(String parent, SftpName entry) =>
      sftp.permissions(sftpChildPath(parent, entry.filename));

  Future<void> setEntryPermissions(
    String parent,
    SftpName entry,
    int mode,
  ) async {
    await sftp.setPermissions(sftpChildPath(parent, entry.filename), mode);
    if (!_closed && parent == _path) await refresh(selectName: entry.filename);
  }

  /// Copies from a captured peer path. The destination owns publication and
  /// both tabs can cancel the same job, including when either session closes.
  Future<void> copyFrom(
    FileWorkspaceController source,
    String sourcePath,
    String directory, {
    required FileCopyRoute route,
    Future<bool> Function(String name)? keepBoth,
    Future<RemoteFileConflictChoice> Function(String name)? onConflict,
    required void Function() onFallback,
  }) async {
    if (!identical(exchange, source.exchange) ||
        identical(source, this) ||
        _closed ||
        busy ||
        source.isClosed ||
        source.busy) {
      return;
    }
    final originalName = paths.posix.basename(sourcePath);
    final writer = await sftp.fileOperations();
    var name = originalName;
    var overwrite = false;
    if (await writer.exists(sftpChildPath(directory, name))) {
      if (_closed || source.isClosed) return;
      final choice = await _conflict(name, keepBoth, onConflict);
      if (_closed ||
          source.isClosed ||
          choice == RemoteFileConflictChoice.cancel ||
          choice == RemoteFileConflictChoice.skip) {
        return;
      }
      overwrite = choice == RemoteFileConflictChoice.replace;
      if (!overwrite) name = await writer.availableName(directory, name);
    }
    if (_closed || busy || source.isClosed || source.busy) return;
    final result = await _runActivity(
      RemoteFileActivityKind.copy,
      originalName,
      (activity) async {
        final done = Completer<void>();
        _peerCopyDone = source._peerCopyDone = done.future;
        source._activity = activity;
        source.notifyListeners();
        try {
          final reader = await source.sftp.fileOperations();
          final plan = await reader.planCopy(sourcePath);
          final same = sharesFilesystem(source);
          final copier = await sftp.copierFrom(
            source.sftp,
            route: same ? FileCopyRoute.local : route,
            sameFilesystem: same,
            destinationHost: host,
            onFallback: onFallback,
          );
          return await writer.copy(
            plan,
            sourcePath,
            directory,
            name,
            source: reader,
            sameFilesystem: same,
            copyFile: copier,
            overwrite: overwrite,
            cancellation: activity._cancellation,
            onProgress: (p) => activity._progress(p.done, p.total),
          );
        } finally {
          _peerCopyDone = source._peerCopyDone = null;
          done.complete();
          source._finishActivity(activity);
        }
      },
    );
    if (!_closed && directory == _path) {
      await refresh(selectName: paths.posix.basename(result));
    }
  }

  /// Moves [entry] of [parent] (default: the current folder) into [directory]
  /// (internal drag; the drag may have opened other folders on the way).
  /// Replaces an existing entry only after an explicit conflict choice.
  Future<void> moveEntry(
    SftpName entry,
    String directory, {
    String? parent,
    Future<RemoteFileConflictChoice> Function(String name)? onConflict,
  }) async {
    final source = sftpChildPath(parent ?? _path, entry.filename);
    if (source == sftpChildPath(directory, entry.filename)) return;
    final operations = await sftp.fileOperations();
    var name = entry.filename;
    var overwrite = false;
    if (onConflict != null &&
        await operations.exists(sftpChildPath(directory, name))) {
      final choice = await onConflict(name);
      if (_closed ||
          choice == RemoteFileConflictChoice.cancel ||
          choice == RemoteFileConflictChoice.skip) {
        return;
      }
      overwrite = choice == RemoteFileConflictChoice.replace;
      if (!overwrite) name = await operations.availableName(directory, name);
    }
    await _runActivity(
      RemoteFileActivityKind.move,
      entry.filename,
      (_) => operations.move(source, directory, name, overwrite: overwrite),
    );
    if (!_closed) await refresh();
  }

  Future<void> renameEntry(
    String parent,
    SftpName entry,
    String newName,
  ) async {
    final operations = await sftp.fileOperations();
    final target = await operations.rename(parent, entry.filename, newName);
    final clip = clipboard;
    if (clip != null &&
        clip.owner == this &&
        (clip.path == sftpChildPath(parent, entry.filename) ||
            isSameOrDescendantPath(
              clip.path,
              sftpChildPath(parent, entry.filename),
            ))) {
      // The clipboard path no longer names the entry the user copied.
      clearClipboard();
    }
    if (!_closed && parent == _path) {
      await refresh(selectName: paths.posix.basename(target));
    }
  }

  /// Bounded preview of what deleting [entry] in [parent] would remove.
  Future<RemoteTreePlan> planDelete(String parent, SftpName entry) async {
    final operations = await sftp.fileOperations();
    return operations.planDelete(sftpChildPath(parent, entry.filename));
  }

  Future<void> deletePlanned(
    String parent,
    SftpName entry,
    RemoteTreePlan plan,
  ) async {
    final operations = await sftp.fileOperations();
    final target = sftpChildPath(parent, entry.filename);
    try {
      await _runActivity(
        RemoteFileActivityKind.delete,
        entry.filename,
        (activity) => operations.delete(
          plan,
          target,
          cancellation: activity._cancellation,
          onProgress: (p) => activity._progress(p.done, p.total),
        ),
      );
    } finally {
      final clip = clipboard;
      if (clip != null &&
          clip.owner == this &&
          isSameOrDescendantPath(clip.path, target)) {
        clearClipboard();
      }
      if (!_closed && parent == _path) await refresh();
    }
  }

  // ------------------------------------------------------------------ uploads

  /// Uploads dropped local files into [directory] with exclusive create.
  ///
  /// [directory] and this controller's connection are captured before any
  /// await. Replacement uploads finish in staging before publication.
  Future<UploadSummary> uploadLocalFiles(
    List<LocalUploadSource> files,
    String directory, {
    required Future<UploadConflictChoice> Function(String name) onConflict,
  }) async {
    if (_closed || busy) return const UploadSummary(0, 0, 0);
    if (protocol != SshTransferProtocol.sftp) {
      throw FormatException(currentL10n.fileManagerDropNeedsSftp);
    }
    if (files.length > fileManagerMaxDroppedFiles) {
      throw FormatException(
        currentL10n.fileManagerDropTooManyFiles(fileManagerMaxDroppedFiles),
      );
    }
    for (final file in files) {
      if (!isSafeSftpBasename(file.name) || file.name.length > 255) {
        throw FormatException(currentL10n.theLocalFileNameIsntA);
      }
      if (file.length < 0 || file.length > sshTransferMaximumBytes) {
        throw FormatException(currentL10n.fileExceeds1GibTransferLimit);
      }
    }
    final operations = await sftp.fileOperations();
    final targets = <(LocalUploadSource, String, bool)>[];
    var skipped = 0;
    final reserved = <String>{};
    for (final file in files) {
      var name = file.name;
      var replace = false;
      if (reserved.contains(name) ||
          await operations.exists(sftpChildPath(directory, name))) {
        if (_closed) return UploadSummary(0, skipped, 0);
        final choice = await onConflict(name);
        if (_closed || choice == UploadConflictChoice.cancel) {
          return UploadSummary(0, skipped, 0);
        }
        if (choice == UploadConflictChoice.skip) {
          skipped++;
          continue;
        }
        replace = choice == UploadConflictChoice.replace;
        if (!replace) {
          name = await operations.availableName(
            directory,
            name,
            reserved: reserved,
          );
        }
      }
      reserved.add(name);
      targets.add((file, name, replace));
    }
    if (targets.isEmpty || _closed || busy) {
      return UploadSummary(0, skipped, 0);
    }
    final upload = uploader ?? _defaultUploader(connection.client);
    var uploaded = 0;
    var failed = 0;
    final activity = RemoteFileActivity._(
      RemoteFileActivityKind.upload,
      targets.first.$2,
      count: targets.length,
    );
    _activity = activity;
    notifyListeners();
    try {
      for (final (file, name, replace) in targets) {
        if (_closed || activity.isCancelled) break;
        activity
          ..name = name
          .._progress(0, file.length);
        final cancellation = SshTransferCancellation();
        activity._transfer = cancellation;
        final job = sshTransferActivity.begin(cancellation);
        try {
          Future<void> send(String destination) => upload(
            remotePath: destination,
            source: file.open(),
            size: file.length,
            cancellation: cancellation,
            onProgress: (p) {
              sshTransferActivity.update(job, p);
              activity._progress(p.transferred, p.total);
            },
          );
          if (replace) {
            await operations.uploadReplacing(
              directory,
              name,
              upload: send,
              cancellation: activity._cancellation,
            );
          } else {
            await send(sftpChildPath(directory, name));
          }
          uploaded++;
        } on SshTransferCancelled {
          break;
        } catch (_) {
          failed++;
        } finally {
          sshTransferActivity.end(job);
          activity._transfer = null;
          activity.index++;
        }
      }
    } finally {
      _finishActivity(activity);
    }
    if (!_closed && directory == _path) await refresh();
    return UploadSummary(uploaded, skipped, failed);
  }

  static RemoteFileUploader _defaultUploader(SSHClient client) {
    final service = SshFileTransferService(client);
    return ({
      required remotePath,
      required source,
      required size,
      required cancellation,
      required onProgress,
    }) => service.upload(
      protocol: SshTransferProtocol.sftp,
      remotePath: remotePath,
      source: source,
      size: size,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  // ---------------------------------------------------------------- downloads

  /// Downloads listed [entries] of [parent] into [target] without asking
  /// anything: files, and folders with everything in them (a drag out of the
  /// window). Folders are planned like a copy, so links and special files
  /// stop the download and the copy limits apply. Each file goes through
  /// the tab's own protocol (SFTP or SCP); shown and cancellable in the
  /// tab's activity bar; [onActivity] gets it as it starts.
  Future<void> downloadEntries(
    String parent,
    List<SftpName> entries,
    LocalDownloadTarget target, {
    void Function(RemoteFileActivity activity)? onActivity,
  }) async {
    if (entries.isEmpty) return;
    if (_closed) throw StateError(currentL10n.theSshSftpSessionIsClosed);
    if (busy) throw StateError(currentL10n.fileManagerBusy);
    final operations = await sftp.fileOperations();
    final plans = <(String, RemoteTreePlan)>[];
    var total = 0;
    for (final entry in entries) {
      if (!isSafeSftpBasename(entry.filename)) {
        throw RemoteFileOperationException(
          RemoteFileOperationError.invalidName,
          name: entry.filename,
        );
      }
      final plan = await operations.planCopy(
        sftpChildPath(parent, entry.filename),
      );
      total += plan.totalBytes;
      if (total > operations.limits.maxTotalBytes) {
        throw const RemoteFileOperationException(
          RemoteFileOperationError.limitExceeded,
        );
      }
      plans.add((entry.filename, plan));
    }
    final download =
        downloader ?? _defaultDownloader(connection.client, protocol);
    await _runActivity(
      RemoteFileActivityKind.download,
      entries.first.filename,
      (activity) async {
        onActivity?.call(activity);
        var done = 0;
        activity._progress(0, total);
        for (final (name, plan) in plans) {
          activity.name = name;
          final root = sftpChildPath(parent, name);
          for (final item in plan.entries) {
            if (_closed || activity.isCancelled) {
              throw const SshTransferCancelled();
            }
            final relative = item.relativePath.isEmpty
                ? const <String>[]
                : item.relativePath.split('/');
            final segments = [name, ...relative];
            if (item.kind == RemoteTreeEntryKind.directory) {
              await target.createDirectory(segments);
              continue;
            }
            var remotePath = root;
            for (final part in relative) {
              remotePath = sftpChildPath(remotePath, part);
            }
            final writer = await target.openFile(segments);
            final cancellation = SshTransferCancellation();
            activity._transfer = cancellation;
            // Cancelled while the file was being opened.
            if (activity.isCancelled) cancellation.cancel();
            final job = sshTransferActivity.begin(cancellation);
            final base = done;
            try {
              done =
                  base +
                  await download(
                    remotePath: remotePath,
                    destination: writer,
                    cancellation: cancellation,
                    onProgress: (p) {
                      sshTransferActivity.update(job, p);
                      activity._progress(base + p.transferred, total);
                    },
                  );
            } finally {
              sshTransferActivity.end(job);
              activity._transfer = null;
            }
          }
        }
      },
    );
  }

  static RemoteFileDownloader _defaultDownloader(
    SSHClient client,
    SshTransferProtocol protocol,
  ) {
    final service = SshFileTransferService(client);
    return ({
      required remotePath,
      required destination,
      required cancellation,
      required onProgress,
    }) => service.download(
      protocol: protocol,
      remotePath: remotePath,
      destination: destination,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }

  Future<void> runTransfer(SshTransferTask task) async {
    if (_closed || busy) {
      await task.abort();
      throw StateError(currentL10n.fileManagerBusy);
    }
    final done = Completer<void>();
    _backgroundTransferDone = done.future;
    try {
      await _runActivity(
        task.upload
            ? RemoteFileActivityKind.upload
            : RemoteFileActivityKind.download,
        paths.posix.basename(task.path),
        (activity) async {
          activity._transfer = task.cancellation;
          final job = sshTransferActivity.begin(task.cancellation);
          try {
            await task.run((progress) {
              sshTransferActivity.update(job, progress);
              activity._progress(progress.transferred, progress.total);
            });
          } finally {
            sshTransferActivity.end(job);
            activity._transfer = null;
          }
        },
      );
      if (!_closed && task.upload && paths.posix.dirname(task.path) == _path) {
        await refresh(selectName: paths.posix.basename(task.path));
      }
    } finally {
      _backgroundTransferDone = null;
      done.complete();
    }
  }

  Future<T> _runActivity<T>(
    RemoteFileActivityKind kind,
    String name,
    Future<T> Function(RemoteFileActivity activity) body,
  ) async {
    if (_closed) throw StateError(currentL10n.theSshSftpSessionIsClosed);
    if (busy) throw StateError(currentL10n.fileManagerBusy);
    final activity = RemoteFileActivity._(kind, name);
    _activity = activity;
    notifyListeners();
    try {
      return await body(activity);
    } finally {
      _finishActivity(activity);
    }
  }

  void _finishActivity(RemoteFileActivity activity) {
    if (!identical(_activity, activity)) return;
    _activity = null;
    if (!_closed) notifyListeners();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _generation++;
    exchange.removeListener(notifyListeners);
    if (exchange.value?.owner == this) clearClipboard();
    _activity?.cancel();
    try {
      await _externalEdits?.close();
      await _backgroundTransferDone?.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      // Give a cancelled transfer its SFTP handles for staging cleanup.
      await _peerCopyDone?.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
      // A paste, move or upload stops at its next check; a Replace between
      // its two renames restores the backup over this same SFTP session.
      await _activityIdle?.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    } finally {
      await sftp.close();
    }
  }

  @override
  void dispose() {
    unawaited(close().catchError((Object _) {}));
    super.dispose();
  }
}

String fileWorkspaceErrorText(Object error) {
  final l10n = currentL10n;
  if (error is FormatException) return error.message;
  if (error is SshTransferCancelled) return l10n.fileManagerCancelled;
  if (error is RemoteFileOperationException) {
    final name = error.name ?? '';
    return switch (error.error) {
      RemoteFileOperationError.destinationExists => l10n.fileManagerErrorExists(
        name,
      ),
      RemoteFileOperationError.sourceChanged =>
        l10n.fileManagerErrorSourceChanged,
      RemoteFileOperationError.intoItself => l10n.fileManagerErrorIntoItself,
      RemoteFileOperationError.unsupportedEntry =>
        l10n.fileManagerErrorUnsupportedEntry(name),
      RemoteFileOperationError.limitExceeded =>
        l10n.fileManagerErrorLimitExceeded(2000, 32),
      RemoteFileOperationError.fileTooLarge =>
        l10n.fileManagerErrorFileTooLarge(name),
      RemoteFileOperationError.invalidName => l10n.invalidFileNameFormat,
      RemoteFileOperationError.cancelled => l10n.fileManagerCancelled,
    };
  }
  if (error is UnsupportedError && error.message != null) {
    // Unsupported errors in this stack carry app-owned localized text only.
    return error.message!;
  }
  return l10n.theFileActionFailedCheckThe;
}
