import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../terminal/session_preview.dart';
import '../contracts.dart';
import 'desktop_attach_client.dart';
import 'terminal_attach_client.dart';

typedef RemotePreviewOpener = Future<RemoteChannel> Function(
  RemoteTargetRef target,
  Map<String, Object?> open, {
  Future<void>? cancel,
});

/// A live, view-only thumbnail of [session], a tab device [deviceId]
/// shares (design §7.8a). It opens on a preview link: no PIN and no
/// prompt; a device that has not authenticated there in full yet gets
/// [SessionPreviewStatus.unavailable] (`PREVIEW_NOT_ALLOWED`).
SessionPreview remoteSessionPreview(
  String deviceId,
  RemoteSessionInfo session,
  RemotePreviewOpener openPreview,
) {
  if (kIsWeb) {
    return SessionPreview.unavailable(RemoteErrorCode.platformUnsupported);
  }
  final ref = RemoteTargetRef(deviceId, instanceId: session.instanceId);
  final cancel = Completer<void>();
  Future<RemoteChannel> open(Map<String, Object?> params) {
    return openPreview(ref, params, cancel: cancel.future);
  }

  void cancelOpen() {
    if (!cancel.isCompleted) cancel.complete();
  }

  switch (session.protocol) {
    case RemoteSessionProtocol.rdp ||
        RemoteSessionProtocol.vnc ||
        RemoteSessionProtocol.adb:
      return SessionPreview.desktop(() async {
        final channel = await open(
          remoteDesktopAttachOpen(
            sessionId: session.sessionId,
            control: false,
            maxFps: 2,
          ),
        );
        final mirror = RemoteMirroredDesktop.attach(channel);
        return DesktopPreviewSource(
          display: mirror.display,
          done: channel.done,
          close: () async {
            cancelOpen();
            await mirror.close();
            mirror.dispose();
          },
        );
      }, onClose: cancelOpen);
    case RemoteSessionProtocol.ssh || RemoteSessionProtocol.telnet:
      return SessionPreview.terminal((resize) async {
        final channel = await open({
          'kind': RemoteChannelKind.attachTerminal,
          'session_id': session.sessionId,
          'mode': 'view',
          'encoding': 'utf8',
          'window': 262144,
        });
        final console = RemoteAttachedConsole(channel, raw: false);
        void onSize() {
          final size = console.size.value;
          if (size != null) resize(size.columns, size.rows);
        }

        console.size.addListener(onSize);
        final size = console.size.value;
        return TerminalPreviewSource(
          output: console.output,
          done: channel.done,
          columns: size?.columns,
          rows: size?.rows,
          close: () async {
            cancelOpen();
            console.size.removeListener(onSize);
            await console.close();
          },
        );
      }, onClose: cancelOpen);
    case RemoteSessionProtocol.console || RemoteSessionProtocol.serial:
      return SessionPreview.unavailable(RemoteErrorCode.unsupportedKind);
  }
}
