import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

/// At most 2 MiB of unacknowledged data per direction, with backpressure.
const sftpTransferChunkBytes = 32 * 1024;
const sftpTransferPendingRequests = 64;

Future<int> writePipelinedSftpFile(
  SftpFile file,
  Stream<Uint8List> source, {
  required int maximumBytes,
  required void Function() checkCancelled,
  Future<void>? cancelled,
  void Function(int bytes)? onProgress,
}) async {
  var received = 0;
  final checked = source.map((chunk) {
    checkCancelled();
    if (received + chunk.length > maximumBytes) {
      throw const FormatException('File changed length during transfer.');
    }
    received += chunk.length;
    return chunk;
  });

  final idle = Completer<void>();
  Timer? timer;
  void armTimeout() {
    timer?.cancel();
    timer = Timer(const Duration(seconds: 30), () {
      if (!idle.isCompleted) {
        idle.completeError(TimeoutException('SFTP transfer stalled.'));
      }
    });
  }

  armTimeout();
  SftpFileWriter? writer;
  var complete = false;
  try {
    writer = file.write(
      checked,
      chunkSize: sftpTransferChunkBytes,
      maxPendingRequests: sftpTransferPendingRequests,
      onProgress: (bytes) {
        checkCancelled();
        armTimeout();
        onProgress?.call(bytes);
      },
    );
    await Future.any<void>([
      writer.done,
      idle.future,
      if (cancelled != null) cancelled.then((_) => checkCancelled()),
    ]);
    checkCancelled();
    complete = true;
    return received;
  } finally {
    timer?.cancel();
    if (!complete) {
      await writer?.abort().timeout(
        const Duration(seconds: 1),
        onTimeout: () {},
      );
    }
  }
}
