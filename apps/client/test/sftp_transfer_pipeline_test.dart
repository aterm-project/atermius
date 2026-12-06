import 'dart:async';
import 'dart:typed_data';

import 'package:aterm_client/ssh/scp_transfer_types.dart';
import 'package:aterm_client/ssh/sftp_transfer_pipeline.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

class _Client extends Fake implements SftpClient {}

class _File extends SftpFile {
  _File() : super(_Client(), Uint8List(0));
  int active = 0, maximumActive = 0;
  final chunks = <int, Uint8List>{};
  @override
  Future<void> writeBytes(
    Uint8List data, {
    int offset = 0,
    int chunkSize = 16384,
    int maxPendingRequests = 64,
  }) async {
    active++;
    if (active > maximumActive) maximumActive = active;
    await Future<void>.delayed(Duration(milliseconds: offset % 3 + 1));
    chunks[offset] = Uint8List.fromList(data);
    active--;
  }
}

void main() {
  test(
    'pipelined writes overlap acknowledgements within a bounded window',
    () async {
      final file = _File();
      final data = Uint8List.fromList(
        List.generate(4 * 1024 * 1024 + 7, (n) => n % 251),
      );
      final progress = <int>[];
      final transferred = await writePipelinedSftpFile(
        file,
        Stream.value(data),
        maximumBytes: data.length,
        checkCancelled: () {},
        onProgress: progress.add,
      );
      expect(transferred, data.length);
      expect(file.maximumActive, greaterThan(1));
      expect(
        file.maximumActive,
        lessThanOrEqualTo(sftpTransferPendingRequests),
      );
      final output = BytesBuilder();
      for (final offset in file.chunks.keys.toList()..sort()) {
        output.add(file.chunks[offset]!);
      }
      expect(output.takeBytes(), data);
      expect(progress.last, data.length);
      expect(progress, orderedEquals(progress.toList()..sort()));
    },
  );

  test('pipelined writes still enforce the byte limit', () async {
    await expectLater(
      writePipelinedSftpFile(
        _File(),
        Stream.value(Uint8List(100)),
        maximumBytes: 99,
        checkCancelled: () {},
      ),
      throwsFormatException,
    );
  });

  test('cancelling a pipeline interrupts the pending stream', () async {
    final cancellation = SshTransferCancellation();
    final source = StreamController<Uint8List>.broadcast();
    final pending = writePipelinedSftpFile(
      _File(),
      source.stream,
      maximumBytes: 100,
      checkCancelled: cancellation.check,
      cancelled: cancellation.whenCancelled,
    );
    await Future<void>.delayed(Duration.zero);
    cancellation.cancel();
    await expectLater(pending, throwsA(isA<SshTransferCancelled>()));
    await source.close();
  });
}
