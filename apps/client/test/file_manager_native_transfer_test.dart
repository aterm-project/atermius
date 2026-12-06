import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:aterm_client/attachments/attachment_file_saver_model.dart';
import 'package:aterm_client/domain/models.dart';
import 'package:aterm_client/ssh/file_workspace_controller.dart';
import 'package:aterm_client/ssh/peer_file_copy.dart';
import 'package:aterm_client/ssh/scp_transfer_service.dart';
import 'package:aterm_client/ssh/ssh_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show debugPrint;

class _Network extends HttpOverrides {}

class _MeteredSocket implements SSHSocket {
  _MeteredSocket(this.inner, {this.delay = Duration.zero});
  final SSHSocket inner;
  final Duration delay;
  int received = 0;
  @override
  Stream<Uint8List> get stream => inner.stream.asyncMap((chunk) async {
    received += chunk.length;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return chunk;
  });
  @override
  StreamSink<List<int>> get sink => inner.sink;
  @override
  Future<void> get done => inner.done;
  @override
  Future<void> close() => inner.close();
  @override
  void destroy() => inner.destroy();
  @override
  Future<void> flush() => inner.flush();
}

class _FixtureConnection extends SshConnection {
  _FixtureConnection({
    required super.client,
    required super.session,
    required this.commands,
  });
  final String commands;
  @override
  Future<SshExecResult> executeRemoteCommand(
    String command, {
    required SshExecCancellation cancellation,
    List<int>? stdinData,
    Duration timeout = const Duration(minutes: 2),
    int maxOutputBytes = 64 * 1024,
    String bashUnavailableMarker = '__ATERMIUS_BASH_UNAVAILABLE__',
  }) => super.executeRemoteCommand(
    'PATH=${quoteSshTransferPath(commands)}:"\$PATH" $command',
    cancellation: cancellation,
    stdinData: stdinData,
    timeout: timeout,
    maxOutputBytes: maxOutputBytes,
    bashUnavailableMarker: bashUnavailableMarker,
  );
}

class _Writer implements AttachmentStreamingSaveWriter {
  final bytes = BytesBuilder();
  bool committed = false, aborted = false;
  @override
  Future<void> write(Uint8List chunk) async => bytes.add(chunk);
  @override
  Future<void> commit() async => committed = true;
  @override
  Future<void> abort() async => aborted = true;
}

void main() {
  final root = Platform.environment['ATERMIUS_FILE_TRANSFER_FIXTURE'];
  final port = int.tryParse(
    Platform.environment['ATERMIUS_FILE_TRANSFER_PORT'] ?? '',
  );
  test(
    'native SSH direct/relay, permissions, overwrite, cancellation and pipeline throughput',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final targetPort = port!;
        final key = await File('$root/client_key').readAsString();
        final sockets = <_MeteredSocket>[];
        final clients = <SSHClient>[];
        Future<_FixtureConnection> connect({
          Duration delay = Duration.zero,
        }) async {
          final socket = _MeteredSocket(
            await SSHSocket.connect('127.0.0.1', targetPort),
            delay: delay,
          );
          sockets.add(socket);
          final client = SSHClient(
            socket,
            username: Platform.environment['USER'] ?? 'root',
            identities: SSHKeyPair.fromPem(key),
            onVerifyHostKey: (_, _) => true,
          );
          clients.add(client);
          await client.authenticated;
          return _FixtureConnection(
            client: client,
            session: await client.shell(),
            commands: '$root/bin',
          );
        }

        FileWorkspaceController? source, target;
        try {
          final sender = await connect(), receiver = await connect();
          await Directory('$root/source').create();
          await Directory('$root/target').create();
          final data = Uint8List(8 * 1024 * 1024 + 19);
          for (var i = 0; i < data.length; i++) {
            data[i] = i % 251;
          }
          await File('$root/source/data.bin').writeAsBytes(data);
          final exchange = RemoteFileExchange();
          source = FileWorkspaceController(
            connection: sender,
            protocol: SshTransferProtocol.sftp,
            host: HostRecord(
              id: 'source',
              name: 'Source',
              address: '127.0.0.1',
              port: targetPort,
            ),
            initialPath: '$root/source',
            exchange: exchange,
          );
          target = FileWorkspaceController(
            connection: receiver,
            protocol: SshTransferProtocol.sftp,
            host: HostRecord(
              id: 'target',
              name: 'Target',
              address: '127.0.0.1',
              port: targetPort,
            ),
            initialPath: '$root/target',
            exchange: exchange,
          );
          await source.refresh();
          await target.refresh();
          final before = sockets.fold<int>(0, (sum, s) => sum + s.received);
          var fallbacks = 0;
          await target.copyFrom(
            source,
            '$root/source/data.bin',
            '$root/target',
            route: FileCopyRoute.direct,
            keepBoth: (_) async => false,
            onFallback: () => fallbacks++,
          );
          final directBytes =
              sockets.fold<int>(0, (sum, s) => sum + s.received) - before;
          expect(fallbacks, 0);
          expect(
            directBytes,
            lessThan(data.length ~/ 8),
            reason: 'direct contents must bypass the app sockets',
          );
          expect(
            sha256.convert(await File('$root/target/data.bin').readAsBytes()),
            sha256.convert(data),
          );

          final entry = target.entries.singleWhere(
            (e) => e.filename == 'data.bin',
          );
          await target.setEntryPermissions('$root/target', entry, 0x1a0);
          expect(await target.entryPermissions('$root/target', entry), 0x1a0);
          final relayBefore = sockets.fold<int>(
            0,
            (sum, s) => sum + s.received,
          );
          await target.copyFrom(
            source,
            '$root/source/data.bin',
            '$root/target',
            route: FileCopyRoute.local,
            onConflict: (_) async => RemoteFileConflictChoice.replace,
            onFallback: () => fallbacks++,
          );
          final relayBytes =
              sockets.fold<int>(0, (sum, s) => sum + s.received) - relayBefore;
          expect(relayBytes, greaterThan(data.length));
          expect(
            sha256.convert(await File('$root/target/data.bin').readAsBytes()),
            sha256.convert(data),
          );

          // A failed explicit direct copy must not silently read the file back.
          final ssh = File('$root/bin/ssh');
          final originalCommand = await ssh.readAsString();
          await ssh.writeAsString('#!/bin/sh\nexit 1\n');
          final failedBefore = sockets.fold<int>(
            0,
            (sum, s) => sum + s.received,
          );
          try {
            await expectLater(
              target.copyFrom(
                source,
                '$root/source/data.bin',
                '$root/target',
                route: FileCopyRoute.direct,
                keepBoth: (_) async => true,
                onFallback: () => fallbacks++,
              ),
              throwsFormatException,
            );
            expect(fallbacks, 0);
            expect(
              sockets.fold<int>(0, (sum, s) => sum + s.received) - failedBefore,
              lessThan(data.length ~/ 8),
            );
          } finally {
            await ssh.writeAsString(originalCommand);
          }

          await Directory('$root/source/same').create();
          source.copyToClipboard(
            source.entries.singleWhere((e) => e.filename == 'data.bin'),
          );
          final sameBefore = sockets.fold<int>(0, (sum, s) => sum + s.received);
          await source.paste('$root/source/same', keepBoth: (_) async => false);
          expect(
            sockets.fold<int>(0, (sum, s) => sum + s.received) - sameBefore,
            lessThan(data.length ~/ 8),
          );
          expect(
            sha256.convert(
              await File('$root/source/same/data.bin').readAsBytes(),
            ),
            sha256.convert(data),
          );

          final service = SshFileTransferService(sender.client);
          Stream<Uint8List> stream() => Stream.fromIterable([
            for (var i = 0; i < data.length; i += 32768)
              Uint8List.sublistView(data, i, (i + 32768).clamp(0, data.length)),
          ]);
          final cancellation = SshTransferCancellation();
          await expectLater(
            service.upload(
              protocol: SshTransferProtocol.sftp,
              remotePath: '$root/source/cancel.bin',
              source: stream(),
              size: data.length,
              cancellation: cancellation,
              onProgress: (p) {
                if (p.transferred > 0) cancellation.cancel();
              },
            ),
            throwsA(isA<SshTransferCancelled>()),
          );
          expect(await File('$root/source/cancel.bin').exists(), isFalse);
          final writer = _Writer();
          await service.download(
            protocol: SshTransferProtocol.sftp,
            remotePath: '$root/source/data.bin',
            destination: writer,
            cancellation: SshTransferCancellation(),
          );
          expect(writer.committed, isTrue);
          expect(
            sha256.convert(writer.bytes.takeBytes()),
            sha256.convert(data),
          );

          final delayed = await connect(delay: const Duration(milliseconds: 5));
          final sftp = await delayed.client.sftp();
          final old = await sftp.open(
            '$root/source/sequential.bin',
            mode:
                SftpFileOpenMode.write |
                SftpFileOpenMode.create |
                SftpFileOpenMode.exclusive,
          );
          final baseline = Stopwatch()..start();
          for (var i = 0; i < data.length; i += 32768) {
            await old.writeBytes(
              Uint8List.sublistView(data, i, (i + 32768).clamp(0, data.length)),
              offset: i,
              maxPendingRequests: 1,
            );
          }
          await old.close();
          baseline.stop();
          await sftp.close();
          final pipeline = Stopwatch()..start();
          await SshFileTransferService(delayed.client).upload(
            protocol: SshTransferProtocol.sftp,
            remotePath: '$root/source/pipelined.bin',
            source: stream(),
            size: data.length,
            cancellation: SshTransferCancellation(),
          );
          pipeline.stop();
          expect(
            sha256.convert(
              await File('$root/source/pipelined.bin').readAsBytes(),
            ),
            sha256.convert(data),
          );
          debugPrint(
            'NATIVE_FILE_TRANSFER_PASS bytes=${data.length} direct_app_received=$directBytes relay_app_received=$relayBytes '
            'sequential_ms=${baseline.elapsedMilliseconds} pipeline_ms=${pipeline.elapsedMilliseconds}',
          );
        } finally {
          await source?.close();
          await target?.close();
          for (final client in clients) {
            client.close();
            await client.done;
          }
        }
      }, _Network());
    },
    skip: root == null || port == null,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
